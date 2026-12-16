#!/usr/bin/env bash
# M3 tests: state rollback stack, login-node limiter, Conda/Mamba/Micromamba & Venv
# providers/runtimes, load/unload/active, atomic failure rollback, and Slurm LN-inherit cleanup.

set -euo pipefail

REPO_ROOT="${COPYET_TEST_REPO_ROOT:-$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)}"
TMP_ROOT="$(mktemp -d)"
trap 'rm -rf -- "$TMP_ROOT"' EXIT

TESTS_PASSED=0
TESTS_FAILED=0

pass() {
    TESTS_PASSED=$((TESTS_PASSED + 1))
    printf '  [ok] %s\n' "$1"
}

fail() {
    TESTS_FAILED=$((TESTS_FAILED + 1))
    printf '  [FAIL] %s\n' "$1" >&2
}

assert_eq() {
    local actual="$1"
    local expected="$2"
    local msg="$3"
    if [ "$actual" = "$expected" ]; then
        pass "$msg"
    else
        fail "$msg (expected: '$expected', actual: '$actual')"
    fi
}

assert_contains() {
    local haystack="$1"
    local needle="$2"
    local msg="$3"
    case "$haystack" in
        *"$needle"*) pass "$msg" ;;
        *) fail "$msg (missing '$needle')" ;;
    esac
}

assert_not_contains() {
    local haystack="$1"
    local needle="$2"
    local msg="$3"
    case "$haystack" in
        *"$needle"*) fail "$msg (unexpected '$needle')" ;;
        *) pass "$msg" ;;
    esac
}

# --- Shared Mock Fixtures ---

FIX_HOME="$TMP_ROOT/home"
MOD_ROOT="$FIX_HOME/.local/share/copyet/modules"
MOCK_ROOT="$TMP_ROOT/mocks"
mkdir -p "$MOD_ROOT" "$MOCK_ROOT"

# 1. Mock Python Venv (safe under set -u)
VENV_A="$MOCK_ROOT/venvs/venv_a"
mkdir -p "$VENV_A/bin"
cat > "$VENV_A/bin/activate" <<'EOF'
_OLD_VIRTUAL_PATH="$PATH"
VIRTUAL_ENV="__VENV_DIR__"
export VIRTUAL_ENV
PATH="$VIRTUAL_ENV/bin:$PATH"
export PATH
_OLD_VIRTUAL_PS1="${PS1:-}"
PS1="(venv_a) ${PS1:-}"
deactivate() {
    if [ -n "${_OLD_VIRTUAL_PATH:-}" ]; then
        PATH="$_OLD_VIRTUAL_PATH"
        export PATH
        unset _OLD_VIRTUAL_PATH
    fi
    if [ -n "${_OLD_VIRTUAL_PS1+x}" ]; then
        PS1="$_OLD_VIRTUAL_PS1"
        unset _OLD_VIRTUAL_PS1
    fi
    unset VIRTUAL_ENV
    unset -f deactivate
}
EOF
sed -i "s|__VENV_DIR__|${VENV_A}|g" "$VENV_A/bin/activate"

VENV_B="$MOCK_ROOT/venvs/venv_b"
mkdir -p "$VENV_B/bin"
cat > "$VENV_B/bin/activate" <<'EOF'
_OLD_VIRTUAL_PATH="$PATH"
VIRTUAL_ENV="__VENV_DIR__"
export VIRTUAL_ENV
PATH="$VIRTUAL_ENV/bin:$PATH"
export PATH
_OLD_VIRTUAL_PS1="${PS1:-}"
PS1="(venv_b) ${PS1:-}"
deactivate() {
    if [ -n "${_OLD_VIRTUAL_PATH:-}" ]; then
        PATH="$_OLD_VIRTUAL_PATH"
        export PATH
        unset _OLD_VIRTUAL_PATH
    fi
    if [ -n "${_OLD_VIRTUAL_PS1+x}" ]; then
        PS1="$_OLD_VIRTUAL_PS1"
        unset _OLD_VIRTUAL_PS1
    fi
    unset VIRTUAL_ENV
    unset -f deactivate
}
EOF
sed -i "s|__VENV_DIR__|${VENV_B}|g" "$VENV_B/bin/activate"

# 2. Mock Conda installation (etc/profile.d/conda.sh + bin/conda)
CONDA_ROOT_MOCK="$MOCK_ROOT/anaconda3"
CONDA_ENV_OK="$MOCK_ROOT/envs/pt24"
CONDA_ENV_FAIL="$MOCK_ROOT/envs/broken_act"
mkdir -p "$CONDA_ROOT_MOCK/etc/profile.d" "$CONDA_ROOT_MOCK/bin" "$CONDA_ENV_OK/conda-meta" "$CONDA_ENV_FAIL/conda-meta"

cat > "$CONDA_ROOT_MOCK/bin/conda" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
chmod +x "$CONDA_ROOT_MOCK/bin/conda"

cat > "$CONDA_ROOT_MOCK/etc/profile.d/conda.sh" <<EOF
export PATH="${CONDA_ROOT_MOCK}/condabin:\$PATH"
EOF
cat >> "$CONDA_ROOT_MOCK/etc/profile.d/conda.sh" <<'EOF'
conda() {
    local sub="${1:-}"
    shift || true
    case "$sub" in
        activate)
            local target="${1:-}"
            if [[ "$target" == *"broken_act"* ]]; then
                echo "mock conda: activation failed" >&2
                return 1
            fi
            export CONDA_PREFIX="$target"
            export CONDA_DEFAULT_ENV="$(basename -- "$target")"
            PS1="(${CONDA_DEFAULT_ENV}) ${PS1:-}"
            return 0
            ;;
        deactivate)
            unset CONDA_PREFIX CONDA_DEFAULT_ENV
            return 0
            ;;
    esac
}
EOF

# 3. Mock Mamba local installation (etc/profile.d/mamba.sh)
MAMBA_ROOT_MOCK="$MOCK_ROOT/miniforge3"
MAMBA_ENV="$MOCK_ROOT/envs/mamba_env"
mkdir -p "$MAMBA_ROOT_MOCK/etc/profile.d" "$MAMBA_ROOT_MOCK/bin" "$MAMBA_ENV/conda-meta"
cat > "$MAMBA_ROOT_MOCK/bin/mamba" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
chmod +x "$MAMBA_ROOT_MOCK/bin/mamba"
cat > "$MAMBA_ROOT_MOCK/etc/profile.d/mamba.sh" <<'EOF'
mamba() {
    local sub="${1:-}"
    shift || true
    case "$sub" in
        activate)
            export CONDA_PREFIX="${1:-}"
            export __MOCK_MANAGER_USED="mamba"
            return 0
            ;;
        deactivate)
            unset CONDA_PREFIX
            return 0
            ;;
    esac
}
EOF

# 4. Mock Micromamba binary (uses `micromamba shell hook --shell bash`)
MMAMBA_BIN="$MOCK_ROOT/local_bin/micromamba"
MMAMBA_ENV="$MOCK_ROOT/envs/mm_env"
mkdir -p "$MOCK_ROOT/local_bin" "$MMAMBA_ENV/conda-meta"
cat > "$MMAMBA_BIN" <<'EOF'
#!/usr/bin/env bash
if [ "${1:-}" = "shell" ] && [ "${2:-}" = "hook" ]; then
    cat <<'HOOK'
micromamba() {
    local sub="${1:-}"
    shift || true
    case "$sub" in
        activate)
            export CONDA_PREFIX="${1:-}"
            export MAMBA_ROOT_PREFIX="/tmp/mm"
            export __MOCK_MANAGER_USED="micromamba"
            return 0
            ;;
        deactivate)
            unset CONDA_PREFIX
            return 0
            ;;
    esac
}
HOOK
    exit 0
fi
exit 1
EOF
chmod +x "$MMAMBA_BIN"

# 5. Mock Lmod function helper file sourced inside test subshells
LMOD_MOCK_SH="$MOCK_ROOT/lmod_mock.sh"
cat > "$LMOD_MOCK_SH" <<EOF
module() {
    local sub="\${1:-}"
    local mod="\${2:-}"
    case "\$sub" in
        load)
            if [ "\$mod" = "BrokenMod/1.0" ]; then
                echo "Lmod error: BrokenMod/1.0 not found" >&2
                return 1
            fi
            if [ "\$mod" = "Anaconda3/2025.06-1" ] || [ "\$mod" = "Anaconda3/2024.02-1" ]; then
                export PATH="${CONDA_ROOT_MOCK}/bin:\$PATH"
            fi
            # Mimic real Lmod single-version-per-family swap
            local fam="\${mod%%/*}"
            local new_loaded="" lm=""
            if [ -n "\${LOADEDMODULES:-}" ]; then
                local parts=()
                IFS=':' read -r -a parts <<< "\$LOADEDMODULES"
                for lm in "\${parts[@]}"; do
                    [ -n "\$lm" ] || continue
                    if [ "\${lm%%/*}" = "\$fam" ]; then
                        continue
                    fi
                    [ -n "\$new_loaded" ] && new_loaded="\${new_loaded}:\${lm}" || new_loaded="\$lm"
                done
            fi
            [ -n "\$new_loaded" ] && export LOADEDMODULES="\${new_loaded}:\${mod}" || export LOADEDMODULES="\$mod"
            printf 'load:%s\n' "\$mod" >> "\${MOCK_LMOD_LOG:-/dev/null}"
            return 0
            ;;
        unload)
            local clean=":\${LOADEDMODULES:-}:"
            clean="\${clean//":\${mod}:"/:}"
            clean="\${clean#:}"
            clean="\${clean%:}"
            export LOADEDMODULES="\$clean"
            printf 'unload:%s\n' "\$mod" >> "\${MOCK_LMOD_LOG:-/dev/null}"
            return 0
            ;;
    esac
}
EOF

# Write test .copyet module files
cat > "$MOD_ROOT/myvenv.copyet" <<EOF
[meta]
schema = 1
type = venv
tags = cpu, test

[runtime]
provider = lmod
source = Python/3.11.5
manager = venv
env_path = ${VENV_A}

[deps]
lmod = CUDA/12.4.0
lmod = UserMod/1.0
path_prepend = /opt/first/bin
path_prepend = /opt/second/bin
path_append = /opt/extra/bin

[env]
HF_HOME = \$HOME/.cache/hf_mod
MOD_ENV_BIN = \$COPYET_ENV_PATH/bin
NEW_ONLY_VAR = hello_copyet
EOF

cat > "$MOD_ROOT/venv_b.copyet" <<EOF
[meta]
schema = 1
type = venv

[runtime]
provider = system
source = /usr/bin/python3
manager = venv
env_path = ${VENV_B}

[env]
SWITCH_VAR = from_b
EOF

cat > "$MOD_ROOT/pt_conda.copyet" <<EOF
[meta]
schema = 1
type = conda

[runtime]
provider = lmod
source = Anaconda3/2025.06-1
manager = conda
env_path = ${CONDA_ENV_OK}

[deps]
lmod = CUDA/12.4.0
path_prepend = /opt/conda_pre/bin
path_append = /opt/conda_app/bin

[env]
CONDA_TEST_VAR = active_pt
EOF

cat > "$MOD_ROOT/mamba_mod.copyet" <<EOF
[meta]
schema = 1
type = conda

[runtime]
provider = local
source = ${MAMBA_ROOT_MOCK}
manager = mamba
env_path = ${MAMBA_ENV}
EOF

cat > "$MOD_ROOT/mm_mod.copyet" <<EOF
[meta]
schema = 1
type = conda

[runtime]
provider = local
source = ${MMAMBA_BIN}
manager = micromamba
env_path = ${MMAMBA_ENV}
EOF

cat > "$MOD_ROOT/fail_lmod.copyet" <<EOF
[meta]
schema = 1
type = venv

[runtime]
provider = system
source = /usr/bin/python3
manager = venv
env_path = ${VENV_A}

[deps]
lmod = GoodDep/1.0
lmod = BrokenMod/1.0
path_prepend = /opt/should_not_persist
EOF

cat > "$MOD_ROOT/fail_runtime.copyet" <<EOF
[meta]
schema = 1
type = conda

[runtime]
provider = lmod
source = Anaconda3/2025.06-1
manager = conda
env_path = ${CONDA_ENV_FAIL}

[deps]
lmod = GoodDep/1.0
path_prepend = /opt/rollback_pre
path_append = /opt/rollback_app

[env]
HF_HOME = /should/rollback
NEW_RB_VAR = should_unset
EOF

cat > "$MOD_ROOT/missing_target.copyet" <<EOF
[meta]
schema = 1
type = venv

[runtime]
provider = system
source = /usr/bin/python3
manager = venv
env_path = /nonexistent/path/venv_missing
EOF

# --- 1. Venv load, active, strict unload & caller set -u safety ---

test_venv_load_active_unload() {
    local lmod_log="$TMP_ROOT/lmod_venv.log"
    : > "$lmod_log"

    local out
    out="$(HOME="$FIX_HOME" MOCK_LMOD_LOG="$lmod_log" COPYET_LIMITER_ENABLE=0 \
        bash --noprofile --norc -c "
            set -u
            source '$LMOD_MOCK_SH'
            source '$REPO_ROOT/init/profile.sh'
            export LOADEDMODULES='UserMod/1.0'
            export HF_HOME='/user/original_hf'
            export USER_KEEP='stay_intact'
            PS1='orig-ps1$ '

            export PATH=\"/user/pre_existing/bin:\$PATH\"

            pyet --no-color load myvenv
            echo \"VENV_AFTER_LOAD=\${VIRTUAL_ENV:-}\"
            echo \"HF_AFTER_LOAD=\${HF_HOME:-}\"
            echo \"MOD_BIN=\${MOD_ENV_BIN:-}\"
            echo \"NEW_VAR=\${NEW_ONLY_VAR:-}\"
            echo \"LMOD_AFTER_LOAD=\${LOADEDMODULES:-}\"
            echo \"PATH_AFTER_LOAD=\$PATH\"
            pyet --no-color active

            pyet --no-color unload
            echo \"VENV_AFTER_UNLOAD=\${VIRTUAL_ENV:-<unset>}\"
            echo \"HF_AFTER_UNLOAD=\${HF_HOME:-<unset>}\"
            echo \"NEW_AFTER_UNLOAD=\${NEW_ONLY_VAR:-<unset>}\"
            echo \"KEEP_AFTER_UNLOAD=\${USER_KEEP:-<unset>}\"
            echo \"LMOD_AFTER_UNLOAD=\${LOADEDMODULES:-<unset>}\"
            echo \"PS1_AFTER_UNLOAD=\${PS1:-<unset>}\"
            echo \"PATH_AFTER_UNLOAD=\$PATH\"
            echo \"ACTIVE_LEFTOVER=\$(env | grep '^COPYET_ACTIVE_' | wc -l)\"
        ")"

    local path_after_unload
    path_after_unload="$(printf '%s\n' "$out" | grep '^PATH_AFTER_UNLOAD=' | head -n 1)"

    assert_contains "$out" "VENV_AFTER_LOAD=${VENV_A}" "venv load activates VIRTUAL_ENV under caller set -u"
    assert_contains "$out" "HF_AFTER_LOAD=${FIX_HOME}/.cache/hf_mod" "venv load expands \$HOME in [env]"
    assert_contains "$out" "MOD_BIN=${VENV_A}/bin" "venv load expands \$COPYET_ENV_PATH in [env]"
    assert_contains "$out" "NEW_VAR=hello_copyet" "venv load sets new [env] key"
    assert_contains "$out" "LMOD_AFTER_LOAD=UserMod/1.0:CUDA/12.4.0:Python/3.11.5" "venv load loads missing Lmod deps without duplicating pre-loaded UserMod/1.0"
    assert_contains "$out" "PATH_AFTER_LOAD=${VENV_A}/bin:/opt/first/bin:/opt/second/bin:" "path_prepend preserves declared priority order"
    assert_contains "$out" "Active copyet module: myvenv" "pyet active shows loaded module"
    assert_contains "$out" "VENV_AFTER_UNLOAD=<unset>" "unload deactivates VIRTUAL_ENV"
    assert_contains "$out" "HF_AFTER_UNLOAD=/user/original_hf" "unload restores prior HF_HOME value"
    assert_contains "$out" "NEW_AFTER_UNLOAD=<unset>" "unload unsets previously unset [env] var"
    assert_contains "$out" "KEEP_AFTER_UNLOAD=stay_intact" "unload leaves unrelated caller env untouched"
    assert_contains "$out" "LMOD_AFTER_UNLOAD=UserMod/1.0" "unload keeps pre-loaded UserMod/1.0 and removes only copyet Lmod deps"
    assert_contains "$out" "PS1_AFTER_UNLOAD=orig-ps1\$ " "unload restores original PS1"
    assert_contains "$path_after_unload" "/user/pre_existing/bin" "unload preserves pre-existing caller PATH entries"
    assert_not_contains "$path_after_unload" "/opt/first/bin" "unload removes copyet path_prepend 1"
    assert_not_contains "$path_after_unload" "/opt/second/bin" "unload removes copyet path_prepend 2"
    assert_not_contains "$path_after_unload" "/opt/extra/bin" "unload removes copyet path_append"
    assert_not_contains "$path_after_unload" "${VENV_A}/bin" "unload removes venv bin from PATH"
    assert_contains "$out" "ACTIVE_LEFTOVER=0" "unload clears all COPYET_ACTIVE_* vars"

    # Verify LIFO Lmod unload order (Python/3.11.5 unloaded before CUDA/12.4.0)
    local log_txt
    log_txt="$(cat "$lmod_log")"
    assert_contains "$log_txt" $'unload:Python/3.11.5\nunload:CUDA/12.4.0' "Lmod deps unloaded in strict LIFO reverse order"
}

# --- 2. Conda, Mamba, and Micromamba manager-native hooks ---

test_conda_mamba_micromamba() {
    local out
    out="$(HOME="$FIX_HOME" COPYET_LIMITER_ENABLE=0 \
        bash --noprofile --norc -c "
            source '$LMOD_MOCK_SH'
            source '$REPO_ROOT/init/profile.sh'

            # Conda via Lmod + shorthand load + mid-session PATH preservation
            pyet --no-color pt_conda
            export PATH=\"\$PATH:/user/session/bin\"
            echo \"CONDA_PRE=\${CONDA_PREFIX:-}\"
            echo \"CONDA_VAR=\${CONDA_TEST_VAR:-}\"
            echo \"CONDA_LMOD=\${LOADEDMODULES:-}\"
            pyet --no-color exit
            echo \"CONDA_POST=\${CONDA_PREFIX:-<unset>}\"
            echo \"CONDA_LMOD_POST=\${LOADEDMODULES:-<unset>}\"
            echo \"CONDA_PATH_POST=\$PATH\"

            # Mamba via local root
            pyet --no-color load mamba_mod
            echo \"MAMBA_PRE=\${CONDA_PREFIX:-}|\${__MOCK_MANAGER_USED:-}\"
            pyet --no-color quit
            echo \"MAMBA_POST=\${CONDA_PREFIX:-<unset>}\"

            # Micromamba via binary hook
            pyet --no-color load mm_mod
            echo \"MM_PRE=\${CONDA_PREFIX:-}|\${__MOCK_MANAGER_USED:-}\"
            pyet --no-color unload
            echo \"MM_POST=\${CONDA_PREFIX:-<unset>}\"
        ")"

    local conda_path_post
    conda_path_post="$(printf '%s\n' "$out" | grep '^CONDA_PATH_POST=' | head -n 1)"

    assert_contains "$out" "CONDA_PRE=${CONDA_ENV_OK}" "shorthand pyet pt_conda activates Conda env"
    assert_contains "$out" "CONDA_VAR=active_pt" "Conda module sets [env]"
    assert_not_contains "$conda_path_post" "${CONDA_ROOT_MOCK}/condabin" "unload removes hook-added condabin from PATH"
    assert_contains "$out" "CONDA_LMOD=CUDA/12.4.0:Anaconda3/2025.06-1" "Conda Lmod provider + deps loaded"
    assert_contains "$out" "CONDA_POST=<unset>" "pyet exit deactivates Conda env"
    assert_contains "$out" "CONDA_LMOD_POST=<unset>" "pyet exit unloads Lmod provider and deps"
    assert_contains "$conda_path_post" "/user/session/bin" "Conda unload preserves PATH entries added during session"
    assert_not_contains "$conda_path_post" "/opt/conda_pre/bin" "Conda unload removes copyet path_prepend"
    assert_not_contains "$conda_path_post" "/opt/conda_app/bin" "Conda unload removes copyet path_append"
    assert_contains "$out" "MAMBA_PRE=${MAMBA_ENV}|mamba" "Mamba local hook activates via mamba"
    assert_contains "$out" "MAMBA_POST=<unset>" "pyet quit deactivates Mamba env"
    assert_contains "$out" "MM_PRE=${MMAMBA_ENV}|micromamba" "Micromamba shell hook activates without eval"
    assert_contains "$out" "MM_POST=<unset>" "pyet unload deactivates Micromamba env"
}

# --- 3. Atomic rollback on mid-load failures & pre-validation protection ---

test_atomic_rollback_on_failure() {
    local out
    out="$(HOME="$FIX_HOME" COPYET_LIMITER_ENABLE=0 \
        bash --noprofile --norc -c "
            source '$LMOD_MOCK_SH'
            source '$REPO_ROOT/init/profile.sh'
            export LOADEDMODULES='KeepMe/1.0'
            export HF_HOME='/keep/hf'
            PS1='clean-ps1$ '

            # Case A: Lmod dep 2 fails -> dep 1 must roll back
            pyet --no-color load fail_lmod >/dev/null 2>&1 && echo 'CASE_A_RC=0' || echo 'CASE_A_RC=1'
            echo \"CASE_A_LMOD=\$LOADEDMODULES\"
            echo \"CASE_A_ACTIVE=\$(env | grep '^COPYET_ACTIVE_' | wc -l)\"

            # Case B: Runtime activation fails after deps/PATH/env -> all must roll back
            pyet --no-color load fail_runtime >/dev/null 2>&1 && echo 'CASE_B_RC=0' || echo 'CASE_B_RC=1'
            echo \"CASE_B_LMOD=\$LOADEDMODULES\"
            echo \"CASE_B_HF=\$HF_HOME\"
            echo \"CASE_B_NEW=\${NEW_RB_VAR:-<unset>}\"
            echo \"CASE_B_PATH=\$PATH\"
            echo \"CASE_B_PS1=\$PS1\"
            echo \"CASE_B_ACTIVE=\$(env | grep '^COPYET_ACTIVE_' | wc -l)\"

            # Case C: Pre-validation fails on target B while A is active -> A must remain active
            pyet --no-color load venv_b >/dev/null
            pyet --no-color load missing_target >/dev/null 2>&1 && echo 'CASE_C_RC=0' || echo 'CASE_C_RC=1'
            echo \"CASE_C_STILL_ACTIVE=\${COPYET_ACTIVE_MODULE:-}\"
            echo \"CASE_C_STILL_VENV=\${VIRTUAL_ENV:-}\"
        ")"

    assert_contains "$out" "CASE_A_RC=1" "failed Lmod dep returns non-zero"
    assert_contains "$out" "CASE_A_LMOD=KeepMe/1.0" "partial Lmod dep rolled back cleanly while keeping KeepMe/1.0"
    assert_contains "$out" "CASE_A_ACTIVE=0" "zero COPYET_ACTIVE_* vars left after Lmod failure"

    assert_contains "$out" "CASE_B_RC=1" "failed Conda activation returns non-zero"
    assert_contains "$out" "CASE_B_LMOD=KeepMe/1.0" "Lmod deps + provider rolled back after runtime failure"
    assert_contains "$out" "CASE_B_HF=/keep/hf" "HF_HOME restored after runtime failure"
    assert_contains "$out" "CASE_B_NEW=<unset>" "new env var unset after runtime failure"
    assert_not_contains "$out" "/opt/rollback_pre" "path_prepend rolled back after runtime failure"
    assert_not_contains "$out" "/opt/rollback_app" "path_append rolled back after runtime failure"
    assert_contains "$out" "CASE_B_PS1=clean-ps1\$ " "PS1 restored after runtime failure"
    assert_contains "$out" "CASE_B_ACTIVE=0" "zero COPYET_ACTIVE_* vars left after runtime failure"

    assert_contains "$out" "CASE_C_RC=1" "missing target env_path fails pre-validation"
    assert_contains "$out" "CASE_C_STILL_ACTIVE=venv_b" "pre-validation failure preserves currently active module"
    assert_contains "$out" "CASE_C_STILL_VENV=${VENV_B}" "pre-validation failure preserves currently active VIRTUAL_ENV"
}

# --- 4. Login-node thread limiter & Slurm LN-inherited cleanup ---

test_limiter_and_slurm_inherit() {
    local out
    out="$(HOME="$FIX_HOME" COPYET_LIMITER_ENABLE=1 COPYET_LIMITER_CORES=4 \
        bash --noprofile --norc -c "
            unset SLURM_JOB_ID PBS_JOBID LSB_JOBID
            source '$REPO_ROOT/init/profile.sh'
            export OMP_NUM_THREADS=2
            unset MKL_NUM_THREADS OPENBLAS_NUM_THREADS

            # 1. Outside Slurm (login node) -> limiter applies
            pyet --no-color load venv_b >/dev/null
            echo \"LN_OMP=\$OMP_NUM_THREADS|MKL=\$MKL_NUM_THREADS|APPLIED=\${COPYET_ACTIVE_LIMITER_APPLIED:-0}\"

            # 2. Simulate sbatch inheriting LN state onto Compute Node (SLURM_JOB_ID set)
            SLURM_JOB_ID=98765 bash --noprofile --norc -c '
                pyet --no-color load venv_b >/dev/null
                echo \"CN_OMP=\${OMP_NUM_THREADS:-<unset>}|MKL=\${MKL_NUM_THREADS:-<unset>}|APPLIED=\${COPYET_ACTIVE_LIMITER_APPLIED:-0}\"
            '

            # 3. Unload on login node restores exact prior values
            pyet --no-color unload >/dev/null
            echo \"RESTORE_OMP=\${OMP_NUM_THREADS:-<unset>}|MKL=\${MKL_NUM_THREADS:-<unset>}\"
            echo \"LIM_SAVED=\$(env | grep '^COPYET_ACTIVE_SAVED_LIM_' | wc -l)\"
        ")"

    assert_contains "$out" "LN_OMP=4|MKL=4|APPLIED=1" "login-node limiter sets thread vars outside Slurm"
    assert_contains "$out" "CN_OMP=2|MKL=<unset>|APPLIED=0" "sbatch child clears LN-inherited limiter and skips applying inside SLURM_JOB_ID"
    assert_contains "$out" "RESTORE_OMP=2|MKL=<unset>" "unload restores prior OMP_NUM_THREADS=2 and unsets MKL_NUM_THREADS"
    assert_contains "$out" "LIM_SAVED=0" "unload removes all COPYET_ACTIVE_SAVED_LIM_* vars"
}

# --- 5. Switching modules & foreign venv deactivation ---

test_switch_and_foreign_env() {
    local out
    out="$(HOME="$FIX_HOME" COPYET_LIMITER_ENABLE=0 \
        bash --noprofile --norc -c "
            source '$LMOD_MOCK_SH'
            source '$REPO_ROOT/init/profile.sh'

            # Activate foreign (non-copyet) venv first
            source '${VENV_A}/bin/activate'
            echo \"FOREIGN_ACTIVE=\${VIRTUAL_ENV:-}\"
            pyet --no-color active
            # Load copyet venv_b -> deactivates foreign venv_a cleanly
            pyet --no-color load venv_b >/dev/null
            echo \"AFTER_FOREIGN_SWITCH=\${VIRTUAL_ENV:-}|SWITCH_VAR=\${SWITCH_VAR:-}\"

            # Switch directly from venv_b to myvenv without manual unload
            pyet --no-color load myvenv >/dev/null
            echo \"AFTER_MOD_SWITCH=\${VIRTUAL_ENV:-}|SWITCH_VAR=\${SWITCH_VAR:-<unset>}|NEW=\${NEW_ONLY_VAR:-}\"
        ")"

    assert_contains "$out" "FOREIGN_ACTIVE=${VENV_A}" "foreign venv activated"
    assert_contains "$out" "External venv : ${VENV_A}" "pyet active reports external non-copyet venv"
    assert_contains "$out" "AFTER_FOREIGN_SWITCH=${VENV_B}|SWITCH_VAR=from_b" "pyet load cleanly switches from foreign venv"
    assert_contains "$out" "AFTER_MOD_SWITCH=${VENV_A}|SWITCH_VAR=<unset>|NEW=hello_copyet" "switching modules reverts previous module env before activating next"
}

# --- 6. Swap-aware Lmod restore & transparent conflict warnings ---

test_lmod_swap_and_conflict_warnings() {
    cat > "$MOD_ROOT/pt_conda24.copyet" <<EOF
[meta]
schema = 1
type = conda

[runtime]
provider = lmod
source = Anaconda3/2024.02-1
manager = conda
env_path = ${CONDA_ENV_OK}
EOF

    # 1. Pre-loaded Anaconda3/2025.06-1 + pyet load venv -> transparent warning, module NOT unloaded
    local v_out
    v_out="$(HOME="$FIX_HOME" COPYET_LIMITER_ENABLE=0 \
        bash --noprofile --norc -c "
            source '$LMOD_MOCK_SH'
            source '$REPO_ROOT/init/profile.sh'
            module load Anaconda3/2025.06-1
            export PYTHONPATH=/tmp/custom_py
            pyet --no-color load venv_b
            echo \"LOADED_AFTER_VENV=\${LOADEDMODULES:-}\"
        " 2>&1)"
    assert_contains "$v_out" "Conda Lmod module 'Anaconda3/2025.06-1' is already loaded" "loading venv warns when Conda Lmod module is loaded"
    assert_contains "$v_out" "PYTHONPATH is set (/tmp/custom_py)" "loading venv warns when PYTHONPATH is set"
    assert_contains "$v_out" "LOADED_AFTER_VENV=Anaconda3/2025.06-1" "loading venv does not silently unload pre-loaded Anaconda3"

    # 2. Pre-loaded Anaconda3/2025.06-1 + pyet load conda built on Anaconda3/2024.02-1 -> swap warn + restore on unload
    local s_out
    s_out="$(HOME="$FIX_HOME" COPYET_LIMITER_ENABLE=0 \
        bash --noprofile --norc -c "
            source '$LMOD_MOCK_SH'
            source '$REPO_ROOT/init/profile.sh'
            module load Anaconda3/2025.06-1
            pyet --no-color load pt_conda24
            echo \"LOADED_DURING=\${LOADEDMODULES:-}\"
            pyet --no-color unload
            echo \"LOADED_AFTER_UNLOAD=\${LOADEDMODULES:-}\"
        " 2>&1)"
    assert_contains "$s_out" "Swapping pre-loaded Lmod module 'Anaconda3/2025.06-1' ->" "conda load warns transparently on same-family Lmod swap"
    assert_contains "$s_out" "LOADED_DURING=Anaconda3/2024.02-1" "same-family Lmod module swapped cleanly during load"
    assert_contains "$s_out" "Restored prior Lmod module: Anaconda3/2025.06-1" "unload announces restoring displaced Lmod module"
    assert_contains "$s_out" "LOADED_AFTER_UNLOAD=Anaconda3/2025.06-1" "unload restores prior Anaconda3/2025.06-1"

    # 3. Pre-loaded different Conda family (Miniforge3/24.3) + pyet load pt_conda24 -> transparent warning
    local d_out
    d_out="$(HOME="$FIX_HOME" COPYET_LIMITER_ENABLE=0 \
        bash --noprofile --norc -c "
            source '$LMOD_MOCK_SH'
            source '$REPO_ROOT/init/profile.sh'
            module load Miniforge3/24.3
            pyet --no-color load pt_conda24
        " 2>&1)"
    assert_contains "$d_out" "Conda Lmod module 'Miniforge3/24.3' is already loaded" "loading conda warns when a different Conda Lmod family is loaded"
}

# --- Run All ---

test_venv_load_active_unload
test_conda_mamba_micromamba
test_atomic_rollback_on_failure
test_limiter_and_slurm_inherit
test_switch_and_foreign_env
test_lmod_swap_and_conflict_warnings

printf '  Result: %d passed, %d failed\n' "$TESTS_PASSED" "$TESTS_FAILED"
[ "$TESTS_FAILED" -eq 0 ]
