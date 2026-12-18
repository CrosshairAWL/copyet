# shellcheck shell=bash
# Provider discovery (Local PATH, System/OS, Lmod) and "forgot creator/platform"
# adoption heuristics for Conda, Python Venv, and Apptainer/Singularity.
# Sourced into caller shell: never use set -e/-u/pipefail or exit.

# --- Internal Helpers ---

__copyet_detect_reset_list() {
    __COPYET_DET_PROVIDERS=()
    __COPYET_DET_SOURCES=()
    __COPYET_DET_MANAGERS=()
    __COPYET_DET_LABELS=()
}

__copyet_detect_add_entry() {
    local prov="$1"
    local src="$2"
    local mgr="$3"
    local label="${4:-}"
    local idx=0

    if [ "${#__COPYET_DET_PROVIDERS[@]}" -gt 0 ]; then
        for idx in "${!__COPYET_DET_PROVIDERS[@]}"; do
            if [ "${__COPYET_DET_PROVIDERS[$idx]}" = "$prov" ] \
                && [ "${__COPYET_DET_SOURCES[$idx]}" = "$src" ] \
                && [ "${__COPYET_DET_MANAGERS[$idx]}" = "$mgr" ]; then
                return 0
            fi
        done
    fi

    if [ -z "$label" ]; then
        label="${prov} (${src}) [${mgr}]"
    fi

    __COPYET_DET_PROVIDERS+=("$prov")
    __COPYET_DET_SOURCES+=("$src")
    __COPYET_DET_MANAGERS+=("$mgr")
    __COPYET_DET_LABELS+=("$label")
}

__copyet_detect_classify_path() {
    local p="$1"
    local home_val="${HOME:-}"
    if [ -n "$home_val" ] && [[ "$p" == "${home_val}"/* ]]; then
        printf 'local'
    else
        printf 'system'
    fi
}

__copyet_detect_lmod_available() {
    declare -F module >/dev/null 2>&1 || command -v module >/dev/null 2>&1
}

# Lists Lmod modules matching extended regex (case-insensitive) from LOADEDMODULES
# and `module -t avail`, deduplicated into __COPYET_DET_LMOD_MATCHES.
__copyet_detect_lmod_matching() {
    local pattern="$1"
    local parts=()
    local line="" item="" trimmed=""
    local -A seen=()

    __COPYET_DET_LMOD_MATCHES=()

    # 1. Check currently loaded modules first
    if [ -n "${LOADEDMODULES:-}" ]; then
        IFS=':' read -r -a parts <<< "$LOADEDMODULES"
        if [ "${#parts[@]}" -gt 0 ]; then
            for item in "${parts[@]}"; do
                [ -n "$item" ] || continue
                if printf '%s\n' "$item" | grep -Eqi "$pattern"; then
                    if [ -z "${seen[$item]+x}" ]; then
                        seen["$item"]=1
                        __COPYET_DET_LMOD_MATCHES+=("$item")
                    fi
                fi
            done
        fi
    fi

    # 2. Scan `module -t avail` (Lmod prints terse list to stderr)
    if __copyet_detect_lmod_available; then
        while IFS= read -r line; do
            line="${line%$'\r'}"
            trimmed="${line#"${line%%[![:space:]]*}"}"
            trimmed="${trimmed%"${trimmed##*[![:space:]]}"}"
            [ -n "$trimmed" ] || continue
            # Skip directory header lines (ending in :) and directory-only entries (ending in /)
            case "$trimmed" in
                *:|*/) continue ;;
            esac
            if printf '%s\n' "$trimmed" | grep -Eqi "$pattern"; then
                if [ -z "${seen[$trimmed]+x}" ]; then
                    seen["$trimmed"]=1
                    __COPYET_DET_LMOD_MATCHES+=("$trimmed")
                fi
            fi
        done < <(module -t avail 2>&1 || true)
    fi

    __copyet_detect_sort_lmod_newest
}

# Sorts __COPYET_DET_LMOD_MATCHES alphabetically by software family (<name>)
# and newest-first (sort -V -r) within each family (numeric versions before tags).
__copyet_detect_sort_lmod_newest() {
    [ "${#__COPYET_DET_LMOD_MATCHES[@]}" -gt 1 ] || return 0

    local item="" fam="" ver=""
    local families=() sorted=()
    local num_vers=() other_vers=() has_flat=0
    local v=""

    while IFS= read -r fam; do
        [ -n "$fam" ] && families+=("$fam")
    done < <(
        for item in "${__COPYET_DET_LMOD_MATCHES[@]}"; do
            printf '%s\n' "${item%%/*}"
        done | LC_ALL=C sort -u
    )

    for fam in "${families[@]}"; do
        num_vers=()
        other_vers=()
        has_flat=0
        for item in "${__COPYET_DET_LMOD_MATCHES[@]}"; do
            if [ "$item" = "$fam" ]; then
                has_flat=1
            elif [ "${item%%/*}" = "$fam" ]; then
                ver="${item#*/}"
                if [[ "$ver" =~ ^[0-9] ]]; then
                    num_vers+=("$ver")
                else
                    other_vers+=("$ver")
                fi
            fi
        done

        if [ "${#num_vers[@]}" -gt 0 ]; then
            while IFS= read -r v; do
                [ -n "$v" ] && sorted+=("${fam}/${v}")
            done < <(printf '%s\n' "${num_vers[@]}" | LC_ALL=C sort -V -r)
        fi
        if [ "${#other_vers[@]}" -gt 0 ]; then
            while IFS= read -r v; do
                [ -n "$v" ] && sorted+=("${fam}/${v}")
            done < <(printf '%s\n' "${other_vers[@]}" | LC_ALL=C sort -V -r)
        fi
        if [ "$has_flat" -eq 1 ]; then
            sorted+=("$fam")
        fi
    done

    if [ "${#sorted[@]}" -gt 0 ]; then
        __COPYET_DET_LMOD_MATCHES=("${sorted[@]}")
    fi
    return 0
}

# Returns 0 if a PATH-discovered root/binary belongs to an available Lmod module
# in __COPYET_DET_LMOD_MATCHES (prevents duplicating loaded Lmod modules as system).
__copyet_detect_path_matches_lmod() {
    local candidate="$1"
    local m=""

    [ -n "$candidate" ] && [ "${#__COPYET_DET_LMOD_MATCHES[@]}" -gt 0 ] || return 1
    for m in "${__COPYET_DET_LMOD_MATCHES[@]}"; do
        case "$m" in
            */*)
                case "$candidate" in
                    *"/${m}"|*"/${m}/"*)
                        return 0
                        ;;
                esac
                ;;
        esac
    done
    return 1
}

# --- Available Provider Scanners ---

__copyet_detect_conda_providers() {
    local mgr="" bin_path="" bin_dir="" root_dir="" prov=""
    local lmod_mod="" inferred_mgr="" local_root=""

    __copyet_detect_reset_list

    # 1. Scan Lmod modules first so loaded Lmod paths aren't duplicated as system
    __copyet_detect_lmod_matching 'conda|anaconda|miniconda|miniforge|mamba'

    # 2. Active PATH executables (skip paths belonging to an Lmod module)
    for mgr in conda mamba micromamba; do
        bin_path="$(type -P "$mgr" 2>/dev/null || true)"
        [ -n "$bin_path" ] || continue
        if __copyet_detect_path_matches_lmod "$bin_path"; then
            continue
        fi
        prov="$(__copyet_detect_classify_path "$bin_path")"
        if [ "$mgr" = "micromamba" ]; then
            __copyet_detect_add_entry "$prov" "$bin_path" "$mgr"
        else
            bin_dir="$(dirname -- "$bin_path")"
            case "$bin_dir" in
                */bin|*/condabin) root_dir="${bin_dir%/*}" ;;
                *) root_dir="$bin_dir" ;;
            esac
            if __copyet_detect_path_matches_lmod "$root_dir"; then
                continue
            fi
            __copyet_detect_add_entry "$prov" "$root_dir" "$mgr"
        fi
    done

    # 3. Register Lmod modules (loaded + avail)
    if [ "${#__COPYET_DET_LMOD_MATCHES[@]}" -gt 0 ]; then
        for lmod_mod in "${__COPYET_DET_LMOD_MATCHES[@]}"; do
            case "${lmod_mod,,}" in
                *micromamba*) inferred_mgr="micromamba" ;;
                *miniforge*|*mambaforge*|*mamba*) inferred_mgr="mamba" ;;
                *) inferred_mgr="conda" ;;
            esac
            __copyet_detect_add_entry "lmod" "$lmod_mod" "$inferred_mgr"
        done
    fi

    # 4. Common local installation roots
    if [ -n "${HOME:-}" ]; then
        for local_root in "${HOME}/miniforge3" "${HOME}/mambaforge" "${HOME}/miniconda3" "${HOME}/anaconda3"; do
            [ -d "$local_root" ] || continue
            if [ -x "${local_root}/bin/mamba" ] || [ -x "${local_root}/condabin/mamba" ] || [ -r "${local_root}/etc/profile.d/mamba.sh" ]; then
                __copyet_detect_add_entry "local" "$local_root" "mamba"
            fi
            if [ -x "${local_root}/bin/conda" ] || [ -x "${local_root}/condabin/conda" ] || [ -r "${local_root}/etc/profile.d/conda.sh" ]; then
                __copyet_detect_add_entry "local" "$local_root" "conda"
            fi
        done

        if [ -x "${HOME}/.local/bin/micromamba" ]; then
            __copyet_detect_add_entry "local" "${HOME}/.local/bin/micromamba" "micromamba"
        fi
    fi

    return 0
}

__copyet_detect_python_label() {
    local prov="$1"
    local bin_path="$2"
    local ver_out=""

    ver_out="$("$bin_path" --version 2>&1 | head -n 1 || true)"
    ver_out="${ver_out%$'\r'}"
    case "$ver_out" in
        Python\ [0-9]*)
            printf '%s (%s — %s) [venv]' "$prov" "$bin_path" "$ver_out"
            ;;
        *)
            printf '%s (%s) [venv]' "$prov" "$bin_path"
            ;;
    esac
}

__copyet_detect_python_providers() {
    local bin_path="" prov="" lmod_mod="" lbl="" real_p="" cand="" base=""
    local -A seen_real=()

    __copyet_detect_reset_list

    # 1. Scan Lmod Python modules first so loaded Lmod Python isn't duplicated as system
    __copyet_detect_lmod_matching '^python3?(/|$)'

    # 2. Active PATH python3 (skip if belonging to an Lmod module)
    bin_path="$(type -P python3 2>/dev/null || true)"
    if [ -n "$bin_path" ] && ! __copyet_detect_path_matches_lmod "$bin_path"; then
        prov="$(__copyet_detect_classify_path "$bin_path")"
        lbl="$(__copyet_detect_python_label "$prov" "$bin_path")"
        __copyet_detect_add_entry "$prov" "$bin_path" "venv" "$lbl"
        real_p="$(readlink -f "$bin_path" 2>/dev/null || printf '%s' "$bin_path")"
        seen_real["$real_p"]=1
    fi

    # 3. Standard system python3 + alternate /usr/bin/python3.<minor> (deduplicated by realpath)
    if [ -x "/usr/bin/python3" ]; then
        real_p="$(readlink -f "/usr/bin/python3" 2>/dev/null || printf '/usr/bin/python3')"
        if [ -z "${seen_real[$real_p]+x}" ]; then
            lbl="$(__copyet_detect_python_label "system" "/usr/bin/python3")"
            __copyet_detect_add_entry "system" "/usr/bin/python3" "venv" "$lbl"
            seen_real["$real_p"]=1
        fi
    fi

    local sys_py_cands=()
    for cand in /usr/bin/python3.[0-9]*; do
        [ -x "$cand" ] && [ ! -d "$cand" ] || continue
        base="$(basename -- "$cand")"
        [[ "$base" =~ ^python3\.[0-9]+$ ]] || continue
        sys_py_cands+=("$cand")
    done

    if [ "${#sys_py_cands[@]}" -gt 0 ]; then
        while IFS= read -r cand; do
            [ -n "$cand" ] || continue
            real_p="$(readlink -f "$cand" 2>/dev/null || printf '%s' "$cand")"
            if [ -z "${seen_real[$real_p]+x}" ]; then
                lbl="$(__copyet_detect_python_label "system" "$cand")"
                __copyet_detect_add_entry "system" "$cand" "venv" "$lbl"
                seen_real["$real_p"]=1
            fi
        done < <(printf '%s\n' "${sys_py_cands[@]}" | LC_ALL=C sort -V -r)
    fi

    # 4. Register Lmod Python modules
    if [ "${#__COPYET_DET_LMOD_MATCHES[@]}" -gt 0 ]; then
        for lmod_mod in "${__COPYET_DET_LMOD_MATCHES[@]}"; do
            __copyet_detect_add_entry "lmod" "$lmod_mod" "venv"
        done
    fi

    return 0
}

__copyet_detect_container_providers() {
    local mgr="" bin_path="" prov="" lmod_mod="" inferred_mgr=""

    __copyet_detect_reset_list

    # 1. Scan Lmod container modules first so loaded Lmod Apptainer isn't duplicated as system
    __copyet_detect_lmod_matching 'apptainer|singularity'

    # 2. Active PATH apptainer / singularity (Phase 2 slots: podman, docker)
    for mgr in apptainer singularity; do
        bin_path="$(type -P "$mgr" 2>/dev/null || true)"
        [ -n "$bin_path" ] || continue
        if __copyet_detect_path_matches_lmod "$bin_path"; then
            continue
        fi
        prov="$(__copyet_detect_classify_path "$bin_path")"
        __copyet_detect_add_entry "$prov" "$bin_path" "$mgr"
    done

    # 3. Register Lmod container modules
    if [ "${#__COPYET_DET_LMOD_MATCHES[@]}" -gt 0 ]; then
        for lmod_mod in "${__COPYET_DET_LMOD_MATCHES[@]}"; do
            case "${lmod_mod,,}" in
                *singularity*) inferred_mgr="singularity" ;;
                *) inferred_mgr="apptainer" ;;
            esac
            __copyet_detect_add_entry "lmod" "$lmod_mod" "$inferred_mgr"
        done
    fi

    return 0
}

# --- "Forgot Creator/Platform" Adoption Heuristics ---

__copyet_detect_match_path_to_lmod() {
    local target_path="$1"
    local pattern="$2"
    local mod="" show_out=""

    __COPYET_MATCHED_LMOD=""
    __copyet_detect_lmod_matching "$pattern"
    [ "${#__COPYET_DET_LMOD_MATCHES[@]}" -gt 0 ] || return 1

    # Fast path: check if target_path directly contains the Lmod module name/version path
    for mod in "${__COPYET_DET_LMOD_MATCHES[@]}"; do
        case "$target_path" in
            *"/${mod}/"*|*"/${mod}")
                __COPYET_MATCHED_LMOD="$mod"
                return 0
                ;;
        esac
    done

    # Deeper check: inspect `module show <mod>` for matching root/PATH prefix
    if __copyet_detect_lmod_available; then
        for mod in "${__COPYET_DET_LMOD_MATCHES[@]}"; do
            show_out="$(module show "$mod" 2>&1 || true)"
            if [ -n "$show_out" ]; then
                case "$show_out" in
                    *"$target_path"*)
                        __COPYET_MATCHED_LMOD="$mod"
                        return 0
                        ;;
                esac
            fi
        done
    fi

    return 1
}

__copyet_detect_adopt_conda() {
    local env_dir="$1"
    local history_file="${env_dir}/conda-meta/history"
    local line="" cmd_str="" cmd_exe="" cmd_base="" inferred_mgr="" inferred_root=""
    local parent_dir="" grand_dir=""

    __COPYET_ADOPT_TYPE="conda"
    __COPYET_ADOPT_AMBIGUOUS=0

    # 1. Parse first `# cmd:` line from conda-meta/history
    if [ -r "$history_file" ]; then
        while IFS= read -r line; do
            line="${line%$'\r'}"
            case "$line" in
                "# cmd:"*)
                    cmd_str="${line#\# cmd:}"
                    cmd_str="${cmd_str#"${cmd_str%%[![:space:]]*}"}"
                    cmd_exe="${cmd_str%%[[:space:]]*}"
                    break
                    ;;
            esac
        done < "$history_file"
    fi

    if [ -n "$cmd_exe" ]; then
        cmd_base="${cmd_exe##*/}"
        case "$cmd_base" in
            *micromamba*) inferred_mgr="micromamba" ;;
            *mamba*)      inferred_mgr="mamba" ;;
            *conda*)      inferred_mgr="conda" ;;
        esac

        if [[ "$cmd_exe" == */* ]]; then
            local exe_dir="${cmd_exe%/*}"
            case "$exe_dir" in
                */bin|*/condabin) inferred_root="${exe_dir%/*}" ;;
                *) inferred_root="$exe_dir" ;;
            esac
        fi
    fi

    # 2. Check parent layout (<conda_root>/envs/<name>)
    if [ -z "$inferred_root" ]; then
        parent_dir="$(dirname -- "$env_dir")"
        if [ "$(basename -- "$parent_dir")" = "envs" ]; then
            grand_dir="$(dirname -- "$parent_dir")"
            if [ -d "${grand_dir}/conda-meta" ] || [ -x "${grand_dir}/bin/conda" ] || [ -x "${grand_dir}/condabin/conda" ]; then
                inferred_root="$grand_dir"
            fi
        fi
    fi

    [ -n "$inferred_mgr" ] || inferred_mgr="conda"

    if [ -n "$inferred_root" ]; then
        __COPYET_ADOPT_HINT="created with ${inferred_mgr} (${inferred_root})"
    else
        __COPYET_ADOPT_HINT="Conda environment (manager inferred: ${inferred_mgr}; origin root unknown)"
    fi

    # 3. Match inferred_root against Lmod, then existing local/system install
    if [ -n "$inferred_root" ]; then
        if __copyet_detect_match_path_to_lmod "$inferred_root" 'conda|anaconda|miniconda|miniforge|mamba'; then
            __COPYET_ADOPT_PROVIDER="lmod"
            __COPYET_ADOPT_SOURCE="$__COPYET_MATCHED_LMOD"
            __COPYET_ADOPT_MANAGER="$inferred_mgr"
            return 0
        fi

        if [ "$inferred_mgr" = "micromamba" ] && [ -x "$cmd_exe" ]; then
            __COPYET_ADOPT_PROVIDER="$(__copyet_detect_classify_path "$cmd_exe")"
            __COPYET_ADOPT_SOURCE="$cmd_exe"
            __COPYET_ADOPT_MANAGER="micromamba"
            return 0
        fi

        if [ -d "$inferred_root" ] && { \
            [ -x "${inferred_root}/bin/${inferred_mgr}" ] \
            || [ -x "${inferred_root}/condabin/${inferred_mgr}" ] \
            || [ -r "${inferred_root}/etc/profile.d/${inferred_mgr}.sh" ]; }; then
            __COPYET_ADOPT_PROVIDER="$(__copyet_detect_classify_path "$inferred_root")"
            __COPYET_ADOPT_SOURCE="$inferred_root"
            __COPYET_ADOPT_MANAGER="$inferred_mgr"
            return 0
        fi
    fi

    # 4. Fallback: original manager missing or ambiguous -> scan working providers
    __COPYET_ADOPT_AMBIGUOUS=1
    __copyet_detect_conda_providers
    if [ "${#__COPYET_DET_PROVIDERS[@]}" -gt 0 ]; then
        __COPYET_ADOPT_PROVIDER="${__COPYET_DET_PROVIDERS[0]}"
        __COPYET_ADOPT_SOURCE="${__COPYET_DET_SOURCES[0]}"
        __COPYET_ADOPT_MANAGER="${__COPYET_DET_MANAGERS[0]}"
    else
        __COPYET_ADOPT_PROVIDER="none"
        __COPYET_ADOPT_SOURCE="none"
        __COPYET_ADOPT_MANAGER="$inferred_mgr"
    fi
    return 0
}

__copyet_detect_adopt_venv() {
    local env_dir="$1"
    local cfg_file="${env_dir}/pyvenv.cfg"
    local line="" key="" val="" py_home="" py_ver=""

    __COPYET_ADOPT_TYPE="venv"
    __COPYET_ADOPT_MANAGER="venv"
    __COPYET_ADOPT_AMBIGUOUS=0

    if [ -r "$cfg_file" ]; then
        while IFS= read -r line || [ -n "$line" ]; do
            line="${line%$'\r'}"
            case "$line" in
                *=*)
                    key="${line%%=*}"
                    val="${line#*=}"
                    key="${key#"${key%%[![:space:]]*}"}"
                    key="${key%"${key##*[![:space:]]}"}"
                    val="${val#"${val%%[![:space:]]*}"}"
                    val="${val%"${val##*[![:space:]]}"}"
                    case "$key" in
                        home)    py_home="$val" ;;
                        version) py_ver="$val" ;;
                    esac
                    ;;
            esac
        done < "$cfg_file"
    fi

    if [ -n "$py_home" ]; then
        __COPYET_ADOPT_HINT="Python ${py_ver:-unknown} venv (home = ${py_home})"

        # Check Lmod first (handles shared /shared/apps/.../Python/3.x/bin paths)
        if __copyet_detect_match_path_to_lmod "$py_home" '^python3?(/|$)'; then
            __COPYET_ADOPT_PROVIDER="lmod"
            __COPYET_ADOPT_SOURCE="$__COPYET_MATCHED_LMOD"
            __COPYET_ADOPT_SUGGEST_LMOD="$__COPYET_MATCHED_LMOD"
            return 0
        fi

        case "$py_home" in
            /usr/bin|/usr/local/bin|/bin)
                __COPYET_ADOPT_PROVIDER="system"
                if [ -x "${py_home}/python3" ]; then
                    __COPYET_ADOPT_SOURCE="${py_home}/python3"
                else
                    __COPYET_ADOPT_SOURCE="$py_home"
                fi
                return 0
                ;;
        esac

        if [ -d "$py_home" ]; then
            __COPYET_ADOPT_PROVIDER="$(__copyet_detect_classify_path "$py_home")"
            if [ -x "${py_home}/python3" ]; then
                __COPYET_ADOPT_SOURCE="${py_home}/python3"
            else
                __COPYET_ADOPT_SOURCE="$py_home"
            fi
            return 0
        fi

        # py_home no longer exists on disk -> ambiguous
        __COPYET_ADOPT_AMBIGUOUS=1
        __COPYET_ADOPT_HINT="Python ${py_ver:-unknown} venv (original home '${py_home}' not found)"
    else
        __COPYET_ADOPT_AMBIGUOUS=1
        __COPYET_ADOPT_HINT="Python venv (missing pyvenv.cfg home)"
    fi

    __copyet_detect_python_providers
    if [ "${#__COPYET_DET_PROVIDERS[@]}" -gt 0 ]; then
        __COPYET_ADOPT_PROVIDER="${__COPYET_DET_PROVIDERS[0]}"
        __COPYET_ADOPT_SOURCE="${__COPYET_DET_SOURCES[0]}"
    else
        __COPYET_ADOPT_PROVIDER="system"
        __COPYET_ADOPT_SOURCE="/usr/bin/python3"
    fi
    return 0
}

__copyet_detect_is_sif_file() {
    local f="$1"
    local header=""

    [ -f "$f" ] && [ -r "$f" ] || return 1

    # Fast extension check first (avoids opening/reading every .sif on NFS)
    case "${f,,}" in
        *.sif|*.simg)
            return 0
            ;;
    esac

    header="$(LC_ALL=C head -c 128 "$f" 2>/dev/null | tr -cd '[:print:]' || true)"
    case "$header" in
        *run-singularity*|*SINGULARITY*|*SIF_MAGIC*)
            return 0
            ;;
    esac

    if command -v apptainer >/dev/null 2>&1 && apptainer sif list "$f" >/dev/null 2>&1; then
        return 0
    fi

    return 1
}

__copyet_detect_adopt_apptainer() {
    local target="$1"

    __COPYET_ADOPT_TYPE="apptainer"
    __COPYET_ADOPT_AMBIGUOUS=0
    if [ -d "$target" ]; then
        __COPYET_ADOPT_HINT="Apptainer/Singularity sandbox directory"
    else
        __COPYET_ADOPT_HINT="Apptainer/Singularity SIF image"
    fi

    __copyet_detect_container_providers
    if [ "${#__COPYET_DET_PROVIDERS[@]}" -gt 0 ]; then
        __COPYET_ADOPT_PROVIDER="${__COPYET_DET_PROVIDERS[0]}"
        __COPYET_ADOPT_SOURCE="${__COPYET_DET_SOURCES[0]}"
        __COPYET_ADOPT_MANAGER="${__COPYET_DET_MANAGERS[0]}"
    else
        __COPYET_ADOPT_AMBIGUOUS=1
        __COPYET_ADOPT_PROVIDER="system"
        __COPYET_ADOPT_SOURCE="apptainer"
        __COPYET_ADOPT_MANAGER="apptainer"
    fi
    return 0
}

# Main adoption classifier. Populates __COPYET_ADOPT_* globals.
# Returns 0 if classified, 1 if unknown/missing.
__copyet_detect_adopt_target() {
    local raw_target="$1"
    local target="$raw_target"
    local home_val="${HOME:-}"

    __COPYET_ADOPT_TYPE="unknown"
    __COPYET_ADOPT_PROVIDER=""
    __COPYET_ADOPT_SOURCE=""
    __COPYET_ADOPT_MANAGER=""
    __COPYET_ADOPT_HINT=""
    __COPYET_ADOPT_SUGGEST_LMOD=""
    __COPYET_ADOPT_AMBIGUOUS=0
    __COPYET_ADOPT_RESOLVED_PATH=""

    if [ "$target" = "~" ]; then
        target="$home_val"
    elif [[ "$target" == \~/* ]]; then
        target="${home_val}/${target#\~/}"
    fi

    # Phase 2 hook: non-file image ref (repo:tag)
    if [ ! -e "$target" ]; then
        if [[ "$target" == *:* ]] && [[ "$target" != /* ]]; then
            __COPYET_ADOPT_HINT="Non-file image reference '${target}' (Docker/Podman adoption is reserved for Phase 2)"
            return 1
        fi
        __COPYET_ADOPT_HINT="Target path does not exist: ${target}"
        return 1
    fi

    # Normalize absolute path cleanly
    if [ -d "$target" ]; then
        local resolved_dir=""
        if resolved_dir="$(cd -L -- "$target" 2>/dev/null && pwd -L)"; then
            target="$resolved_dir"
        fi
    else
        local dir_part base_part
        if ! dir_part="$(cd -L -- "$(dirname -- "$target")" 2>/dev/null && pwd -L)"; then
            dir_part="$(dirname -- "$target")"
        fi
        base_part="$(basename -- "$target")"
        target="${dir_part}/${base_part}"
    fi
    __COPYET_ADOPT_RESOLVED_PATH="$target"

    # 1. Conda environment
    if [ -d "${target}/conda-meta" ]; then
        __copyet_detect_adopt_conda "$target"
        return 0
    fi

    # 2. Python Venv
    if [ -f "${target}/pyvenv.cfg" ] || [ -r "${target}/bin/activate" ]; then
        __copyet_detect_adopt_venv "$target"
        return 0
    fi

    # 3. Apptainer/Singularity SIF file or sandbox directory
    if __copyet_detect_is_sif_file "$target" \
        || { [ -d "$target" ] && { [ -d "${target}/.singularity.d" ] || [ -f "${target}/singularity" ]; }; }; then
        __copyet_detect_adopt_apptainer "$target"
        return 0
    fi

    __COPYET_ADOPT_HINT="Could not identify '${target}' as a Conda env, Python venv, or Apptainer image"
    return 1
}

# --- Bounded Unmanaged Target Discovery (for `pyet create` adopt picker) ---

__copyet_detect_canon_path() {
    local p="$1"
    local c=""
    if c="$(readlink -f -- "$p" 2>/dev/null)" && [ -n "$c" ]; then
        printf '%s' "$c"
    else
        printf '%s' "$p"
    fi
}

__copyet_detect_collect_managed_paths() {
    local extra_root="${1:-}"
    local global_only="${2:-0}"
    local roots=() all_files=()
    local r="" sub="" existing="" raw_line="" ep="" c=""
    local home_val="${HOME:-}"
    local root_seen=0

    unset __COPYET_MANAGED_SET
    declare -gA __COPYET_MANAGED_SET=()

    if [ "$global_only" -eq 1 ]; then
        # Global adopt: filter only against global category roots (never private user modules)
        local gdir="${__COPYET_CFG_GLOBAL_MODULES_DIR:-}"
        if [ -n "$gdir" ] && [ -d "$gdir" ]; then
            while IFS= read -r sub; do
                [ -n "$sub" ] || continue
                case "${sub##*/}" in
                    .*) continue ;;
                esac
                roots+=("$sub")
            done < <(find "$gdir" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | LC_ALL=C sort)
        fi
    elif declare -F __copyet_registry_get_roots >/dev/null 2>&1; then
        __copyet_registry_get_roots
        if [ "${#__COPYET_REG_ROOTS[@]}" -gt 0 ]; then
            roots=("${__COPYET_REG_ROOTS[@]}")
        fi
    fi

    if [ -n "$extra_root" ]; then
        root_seen=0
        if [ "${#roots[@]}" -gt 0 ]; then
            for existing in "${roots[@]}"; do
                if [ "$existing" = "$extra_root" ]; then
                    root_seen=1
                    break
                fi
            done
        fi
        [ "$root_seen" -eq 0 ] && roots+=("$extra_root")
    fi

    if [ "${#roots[@]}" -eq 0 ] || ! declare -F __copyet_registry_scan_root >/dev/null 2>&1; then
        return 0
    fi

    for r in "${roots[@]}"; do
        [ -d "$r" ] || continue
        __copyet_registry_scan_root "$r" >/dev/null 2>&1 || continue
        if [ "${#__COPYET_SCAN_FILES[@]}" -gt 0 ]; then
            all_files+=("${__COPYET_SCAN_FILES[@]}")
        fi
    done

    [ "${#all_files[@]}" -gt 0 ] || return 0

    # Single-process POSIX awk pass extracts [runtime] env_path across all .copyet files
    while IFS= read -r raw_line; do
        [ -n "$raw_line" ] || continue
        ep="$raw_line"
        ep="${ep//\$\{HOME\}/$home_val}"
        ep="${ep//\$HOME/$home_val}"
        if [ "$ep" = "~" ]; then
            ep="$home_val"
        elif [[ "$ep" == \~/* ]]; then
            ep="${home_val}/${ep#\~/}"
        fi
        [ -e "$ep" ] || continue
        c="$(__copyet_detect_canon_path "$ep")"
        __COPYET_MANAGED_SET["$c"]=1
    done < <(awk '
        FNR == 1 { sec = ""; found = 0 }
        found { next }
        {
            sub(/\r$/, "")
            line = $0
            sub(/^[[:space:]]+/, "", line)
            sub(/[[:space:]]+$/, "", line)
            if (line == "" || substr(line, 1, 1) == "#") next
            if (substr(line, 1, 1) == "[" && substr(line, length(line), 1) == "]") {
                sec = substr(line, 2, length(line) - 2)
                sub(/^[[:space:]]+/, "", sec)
                sub(/[[:space:]]+$/, "", sec)
                next
            }
            if (sec == "runtime") {
                eq = index(line, "=")
                if (eq > 0) {
                    key = substr(line, 1, eq - 1)
                    sub(/[[:space:]]+$/, "", key)
                    if (key == "env_path") {
                        val = substr(line, eq + 1)
                        sub(/^[[:space:]]+/, "", val)
                        sub(/[[:space:]]+#.*$/, "", val)
                        sub(/[[:space:]]+$/, "", val)
                        if (length(val) >= 2 && ((substr(val, 1, 1) == "\"" && substr(val, length(val), 1) == "\"") || (substr(val, 1, 1) == "\047" && substr(val, length(val), 1) == "\047"))) {
                            val = substr(val, 2, length(val) - 2)
                        }
                        if (val != "") print val
                        found = 1
                    }
                }
            }
        }
    ' "${all_files[@]}" 2>/dev/null)

    return 0
}

__copyet_detect_add_unmanaged() {
    local cand_path="$1"
    local cand_type="$2"
    local canon=""

    [ -e "$cand_path" ] || return 0
    canon="$(__copyet_detect_canon_path "$cand_path")"

    if [ -n "${__COPYET_UNMANAGED_SEEN[$canon]+x}" ]; then
        return 0
    fi

    if [ -n "${__COPYET_MANAGED_SET[$canon]+x}" ]; then
        __COPYET_UNMANAGED_SEEN["$canon"]=1
        __COPYET_UNMANAGED_MANAGED_COUNT=$((__COPYET_UNMANAGED_MANAGED_COUNT + 1))
        return 0
    fi

    __COPYET_UNMANAGED_SEEN["$canon"]=1
    __COPYET_UNMANAGED_PATHS+=("$cand_path")
    __COPYET_UNMANAGED_TYPES+=("$cand_type")
}

# Bounded, shallow scan for unmanaged Conda/Mamba/Micromamba and Python venv envs.
# Populates __COPYET_UNMANAGED_PATHS, __COPYET_UNMANAGED_TYPES, __COPYET_UNMANAGED_MANAGED_COUNT.
__copyet_detect_unmanaged_python() {
    local extra_mod_root="${1:-}"
    local global_base="${2:-}"
    local global_only="${3:-0}"
    local home_val="${HOME:-}"
    local base="" d="" line="" trimmed=""

    __COPYET_UNMANAGED_PATHS=()
    __COPYET_UNMANAGED_TYPES=()
    __COPYET_UNMANAGED_MANAGED_COUNT=0
    unset __COPYET_UNMANAGED_SEEN
    declare -gA __COPYET_UNMANAGED_SEEN=()

    __copyet_detect_collect_managed_paths "$extra_mod_root" "$global_only"

    # 1. Conda environments registered in ~/.conda/environments.txt (fast file read)
    if [ -n "$home_val" ] && [ -r "${home_val}/.conda/environments.txt" ]; then
        while IFS= read -r line || [ -n "$line" ]; do
            line="${line%$'\r'}"
            trimmed="${line#"${line%%[![:space:]]*}"}"
            trimmed="${trimmed%"${trimmed##*[![:space:]]}"}"
            [ -n "$trimmed" ] || continue
            case "$trimmed" in
                \#*) continue ;;
            esac
            [ -d "${trimmed}/conda-meta" ] || continue
            # Skip base Conda/Mamba/Miniforge installation roots themselves
            if [ -x "${trimmed}/condabin/conda" ] || [ -r "${trimmed}/etc/profile.d/conda.sh" ] || [ -x "${trimmed}/bin/conda" ]; then
                continue
            fi
            __copyet_detect_add_unmanaged "$trimmed" "conda"
        done < "${home_val}/.conda/environments.txt"
    fi

    # 2. Shallow 1-level scan of standard Conda env directories
    local conda_bases=()
    [ -n "$global_base" ] && conda_bases+=("${global_base}/envs")
    [ -n "${__COPYET_CFG_DEFAULT_CONDA_ENV_DIR:-}" ] && conda_bases+=("$__COPYET_CFG_DEFAULT_CONDA_ENV_DIR")
    [ -n "${__COPYET_CFG_DEFAULT_ENV_DIR:-}" ] && conda_bases+=("$__COPYET_CFG_DEFAULT_ENV_DIR")
    if [ -n "$home_val" ]; then
        conda_bases+=(
            "${home_val}/.conda/envs"
            "${home_val}/miniforge3/envs"
            "${home_val}/miniconda3/envs"
            "${home_val}/anaconda3/envs"
            "${home_val}/mambaforge/envs"
            "${home_val}/micromamba/envs"
        )
    fi

    for base in "${conda_bases[@]}"; do
        [ -d "$base" ] || continue
        for d in "${base}"/*; do
            [ -d "$d" ] || continue
            if [ -d "${d}/conda-meta" ]; then
                __copyet_detect_add_unmanaged "$d" "conda"
            fi
        done
    done

    # 3. Shallow 1-level scan of standard Python venv directories + CWD
    local venv_bases=()
    [ -n "$global_base" ] && venv_bases+=("${global_base}/envs")
    [ -n "${__COPYET_CFG_DEFAULT_ENV_DIR:-}" ] && venv_bases+=("$__COPYET_CFG_DEFAULT_ENV_DIR")
    if [ -n "$home_val" ]; then
        venv_bases+=(
            "${home_val}/venvs"
            "${home_val}/.venvs"
            "${home_val}/.virtualenvs"
            "${home_val}"
        )
    fi

    for base in "${venv_bases[@]}"; do
        [ -d "$base" ] || continue
        for d in "${base}"/*; do
            [ -d "$d" ] || continue
            if [ -f "${d}/pyvenv.cfg" ] && [ ! -d "${d}/conda-meta" ]; then
                __copyet_detect_add_unmanaged "$d" "venv"
            fi
        done
    done

    # Check current directory (.venv and immediate subdirs with pyvenv.cfg)
    local cwd_path=""
    cwd_path="$(pwd -L 2>/dev/null || pwd)"
    if [ -d "${cwd_path}/.venv" ] && [ -f "${cwd_path}/.venv/pyvenv.cfg" ]; then
        __copyet_detect_add_unmanaged "${cwd_path}/.venv" "venv"
    fi
    for d in "${cwd_path}"/*; do
        [ -d "$d" ] || continue
        if [ -f "${d}/pyvenv.cfg" ] && [ ! -d "${d}/conda-meta" ]; then
            __copyet_detect_add_unmanaged "$d" "venv"
        fi
    done

    return 0
}

# Bounded, shallow scan for unmanaged Apptainer/Singularity .sif files & sandboxes.
# Populates __COPYET_UNMANAGED_PATHS, __COPYET_UNMANAGED_TYPES, __COPYET_UNMANAGED_MANAGED_COUNT.
__copyet_detect_unmanaged_containers() {
    local extra_mod_root="${1:-}"
    local global_base="${2:-}"
    local global_only="${3:-0}"
    local home_val="${HOME:-}"
    local base="" f="" d="" cwd_path=""

    __COPYET_UNMANAGED_PATHS=()
    __COPYET_UNMANAGED_TYPES=()
    __COPYET_UNMANAGED_MANAGED_COUNT=0
    unset __COPYET_UNMANAGED_SEEN
    declare -gA __COPYET_UNMANAGED_SEEN=()

    __copyet_detect_collect_managed_paths "$extra_mod_root" "$global_only"

    cwd_path="$(pwd -L 2>/dev/null || pwd)"
    local img_bases=()
    [ -n "$global_base" ] && img_bases+=("${global_base}/images")
    [ -n "${__COPYET_CFG_DEFAULT_IMAGE_DIR:-}" ] && img_bases+=("$__COPYET_CFG_DEFAULT_IMAGE_DIR")
    if [ -n "$home_val" ]; then
        img_bases+=(
            "${home_val}/containers"
            "${home_val}/images"
            "${home_val}/apptainer"
            "${home_val}/singularity"
        )
    fi
    img_bases+=("$cwd_path")

    for base in "${img_bases[@]}"; do
        [ -d "$base" ] || continue
        for f in "${base}"/*.sif "${base}"/*.simg; do
            [ -f "$f" ] || continue
            if __copyet_detect_is_sif_file "$f"; then
                __copyet_detect_add_unmanaged "$f" "apptainer"
            fi
        done
        for d in "${base}"/*; do
            [ -d "$d" ] || continue
            if [ -d "${d}/.singularity.d" ] || [ -f "${d}/singularity" ]; then
                __copyet_detect_add_unmanaged "$d" "apptainer"
            fi
        done
    done

    return 0
}

# Bounded 1-level scan of a user-entered directory for unmanaged targets.
# Usage: __copyet_detect_scan_dir_targets <dir> <python|container> [extra_mod_root] [global_only:0|1]
__copyet_detect_scan_dir_targets() {
    local scan_dir="$1"
    local domain="$2"
    local extra_mod_root="${3:-}"
    local global_only="${4:-0}"
    local f="" d=""

    __COPYET_UNMANAGED_PATHS=()
    __COPYET_UNMANAGED_TYPES=()
    __COPYET_UNMANAGED_MANAGED_COUNT=0
    unset __COPYET_UNMANAGED_SEEN
    declare -gA __COPYET_UNMANAGED_SEEN=()

    [ -d "$scan_dir" ] || return 1
    __copyet_detect_collect_managed_paths "$extra_mod_root" "$global_only"

    if [ "$domain" = "container" ]; then
        for f in "${scan_dir}"/*.sif "${scan_dir}"/*.simg; do
            [ -f "$f" ] || continue
            if __copyet_detect_is_sif_file "$f"; then
                __copyet_detect_add_unmanaged "$f" "apptainer"
            fi
        done
        for d in "${scan_dir}"/*; do
            [ -d "$d" ] || continue
            if [ -d "${d}/.singularity.d" ] || [ -f "${d}/singularity" ]; then
                __copyet_detect_add_unmanaged "$d" "apptainer"
            fi
        done
    else
        if [ -d "${scan_dir}/.venv" ] && [ -f "${scan_dir}/.venv/pyvenv.cfg" ]; then
            __copyet_detect_add_unmanaged "${scan_dir}/.venv" "venv"
        fi
        for d in "${scan_dir}"/*; do
            [ -d "$d" ] || continue
            if [ -d "${d}/conda-meta" ]; then
                if [ -x "${d}/condabin/conda" ] || [ -r "${d}/etc/profile.d/conda.sh" ] || [ -x "${d}/bin/conda" ]; then
                    continue
                fi
                __copyet_detect_add_unmanaged "$d" "conda"
            elif [ -f "${d}/pyvenv.cfg" ]; then
                __copyet_detect_add_unmanaged "$d" "venv"
            fi
        done
    fi

    return 0
}
