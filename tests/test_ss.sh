#!/usr/bin/env bash
# M4 tests: Slurm submit-script scanner (`pyet ss [script]`) for Open OnDemand Job Composer.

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

# --- Fixtures ---

FIX_HOME="$TMP_ROOT/home"
MOD_ROOT="$FIX_HOME/.local/share/copyet/modules"
VENV_DIR="$TMP_ROOT/venv_ss"
mkdir -p "$MOD_ROOT" "$VENV_DIR/bin"

cat > "$VENV_DIR/bin/activate" <<EOF
VIRTUAL_ENV="${VENV_DIR}"
export VIRTUAL_ENV
deactivate() { unset VIRTUAL_ENV; unset -f deactivate; }
EOF

cat > "$MOD_ROOT/pt24.copyet" <<EOF
[meta]
schema = 1
type = venv

[runtime]
provider = system
source = /usr/bin/python3
manager = venv
env_path = ${VENV_DIR}

[env]
SS_LOADED_VAR = yes_from_ss
EOF

LMOD_MOCK="$TMP_ROOT/lmod_mock.sh"
cat > "$LMOD_MOCK" <<'EOF'
module() {
    printf 'module %s\n' "$*" >> "${SS_LMOD_LOG:-/dev/null}"
    if [ "${1:-}" = "purge" ]; then
        export LOADEDMODULES=""
    elif [ "${1:-}" = "load" ]; then
        shift
        local m
        for m in "$@"; do
            if [ -z "${LOADEDMODULES:-}" ]; then
                export LOADEDMODULES="$m"
            else
                export LOADEDMODULES="${LOADEDMODULES}:${m}"
            fi
        done
    fi
}
ml() {
    printf 'ml %s\n' "$*" >> "${SS_LMOD_LOG:-/dev/null}"
    export ML_CALLED="$*"
}
EOF

# --- 1. Auto-detect single #SBATCH script, replay directives, ignore job commands & injections ---

test_ss_autodetect_and_safety() {
    local work_dir="$TMP_ROOT/job_single"
    local lmod_log="$TMP_ROOT/ss_lmod.log"
    local pwn_marker="$TMP_ROOT/ss_pwned"
    mkdir -p "$work_dir"
    : > "$lmod_log"

    cat > "$work_dir/train.slurm" <<EOF
#!/bin/bash
#SBATCH --job-name=pt-train
#SBATCH --gres=gpu:1

# Should be replayed safely
module purge
module load \\
    CUDA/12.4.0 cuDNN/9.1
ml OpenMPI/5.0.0
export COPYET_CONTAINER_FLAGS="--bind \$PWD/data:/data"
pyet load pt24

# Dangerous / unrelated lines MUST NOT execute
touch "$pwn_marker"
module load CUDA/12.4.0; touch "$pwn_marker"
pyet load pt24 \$(touch "$pwn_marker")
pyet ss
srun python train.py
EOF

    local out err
    out="$(cd "$work_dir" && HOME="$FIX_HOME" SS_LMOD_LOG="$lmod_log" COPYET_LIMITER_ENABLE=0 \
        bash --noprofile --norc -c "
            source '$LMOD_MOCK'
            source '$REPO_ROOT/init/profile.sh'
            pyet --no-color ss
            echo \"LMOD=\$LOADEDMODULES\"
            echo \"ML=\$ML_CALLED\"
            echo \"VENV=\${VIRTUAL_ENV:-}\"
            echo \"SS_VAR=\${SS_LOADED_VAR:-}\"
            echo \"CFLAGS=\${COPYET_CONTAINER_FLAGS:-}\"
        " 2>"$TMP_ROOT/ss.err")"
    err="$(cat "$TMP_ROOT/ss.err")"

    if [ ! -e "$pwn_marker" ]; then
        pass "ss never executes job commands or shell injections"
    else
        fail "SECURITY: ss executed payload!"
    fi
    assert_contains "$out" "| pyet ss ---" "ss displays bordered splash card"
    assert_contains "$out" "Scanning      : train.slurm" "ss auto-detects single #SBATCH script in CWD"
    assert_contains "$out" "LMOD=CUDA/12.4.0:cuDNN/9.1" "ss replays module purge and multi-line module load"
    assert_contains "$out" "ML=OpenMPI/5.0.0" "ss replays ml directive"
    assert_contains "$out" "VENV=${VENV_DIR}" "ss replays pyet load into caller shell"
    assert_contains "$out" "SS_VAR=yes_from_ss" "ss activates module [env] vars"
    assert_contains "$out" "CFLAGS=--bind ${work_dir}/data:/data" "ss parses export COPYET_CONTAINER_FLAGS with \$PWD safely"
    assert_contains "$err" "skipped unsafe shell metacharacters" "ss warns and skips lines with ; or \$()"
    assert_contains "$err" "skipped recursive 'ss' invocation" "ss blocks recursive pyet ss"
}

# --- 2. Dry-run mode & explicit script path ---

test_ss_dry_run_and_explicit() {
    local work_dir="$TMP_ROOT/job_multi"
    mkdir -p "$work_dir"

    cat > "$work_dir/job1.slurm" <<'EOF'
#!/bin/bash
#SBATCH --job-name=one
module load GCC/13.2.0
pyet load pt24
EOF
    cat > "$work_dir/job2.slurm" <<'EOF'
#!/bin/bash
#SBATCH --job-name=two
pyet load pt24
EOF

    # Multiple #SBATCH scripts in non-interactive mode must fail cleanly and list candidates
    local multi_err rc=0
    set +e
    multi_err="$(cd "$work_dir" && HOME="$FIX_HOME" \
        bash --noprofile --norc -c "source '$REPO_ROOT/init/profile.sh'; pyet --no-color ss" 2>&1)"
    rc=$?
    set -e
    assert_eq "$rc" "1" "ss exits 1 when multiple #SBATCH scripts exist non-interactively"
    assert_contains "$multi_err" "job1.slurm" "lists candidate job1.slurm"
    assert_contains "$multi_err" "job2.slurm" "lists candidate job2.slurm"

    # Explicit script with --dry-run previews without modifying environment
    local dry_out
    dry_out="$(cd "$work_dir" && HOME="$FIX_HOME" \
        bash --noprofile --norc -c "
            source '$REPO_ROOT/init/profile.sh'
            pyet --no-color ss --dry-run job1.slurm
            echo \"VENV=\${VIRTUAL_ENV:-<unset>}\"
        ")"
    assert_contains "$dry_out" "[DRY] module load GCC/13.2.0" "dry-run previews module load"
    assert_contains "$dry_out" "[DRY] pyet load pt24" "dry-run previews pyet load"
    assert_contains "$dry_out" "VENV=<unset>" "dry-run does not mutate shell environment"

    # Empty dir with zero #SBATCH scripts exits 1
    local empty_dir="$TMP_ROOT/job_empty"
    mkdir -p "$empty_dir"
    printf 'not a slurm script\n' > "$empty_dir/notes.txt"
    set +e
    (cd "$empty_dir" && HOME="$FIX_HOME" bash --noprofile --norc -c "source '$REPO_ROOT/init/profile.sh'; pyet --no-color ss") >/dev/null 2>&1
    rc=$?
    set -e
    assert_eq "$rc" "1" "ss exits 1 when no #SBATCH script exists in CWD"
}

# --- Run All ---

test_ss_autodetect_and_safety
test_ss_dry_run_and_explicit

printf '  Result: %d passed, %d failed\n' "$TESTS_PASSED" "$TESTS_FAILED"
[ "$TESTS_FAILED" -eq 0 ]
