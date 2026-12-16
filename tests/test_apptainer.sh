#!/usr/bin/env bash
# M4 tests: Apptainer/Singularity provider & runtime, GPU auto-detect/conflict/dedup,
# trap-safe interactive shim, non-clobbering APPTAINER_BIND, and bin/pyet-run batch runner.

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
MOCK_BIN="$TMP_ROOT/mock_bin"
IMG_DIR="$TMP_ROOT/images"
mkdir -p "$MOD_ROOT" "$MOCK_BIN" "$IMG_DIR"

SIF_FILE="$IMG_DIR/pytorch_2.4.sif"
printf 'run-singularity mock sif\n' > "$SIF_FILE"

# Mock apptainer executable: records argv & env to MOCK_APP_LOG, and optionally simulates shim exit
cat > "$MOCK_BIN/apptainer" <<'EOF'
#!/usr/bin/env bash
log="${MOCK_APP_LOG:-/dev/null}"
{
    printf 'ARGV:'
    for a in "$@"; do
        printf ' [%s]' "$a"
    done
    printf '\n'
    printf 'APPTAINER_BIND=%s\n' "${APPTAINER_BIND:-}"
    printf 'APPTAINERENV_PREPEND_PATH=%s\n' "${APPTAINERENV_PREPEND_PATH:-}"
    printf 'APPTAINERENV_COPYET_IN_CONTAINER=%s\n' "${APPTAINERENV_COPYET_IN_CONTAINER:-}"
    printf 'APPTAINER_TMPDIR=%s\n' "${APPTAINER_TMPDIR:-}"
    printf 'APPTAINER_CACHEDIR=%s\n' "${APPTAINER_CACHEDIR:-}"
    if declare -F pyet >/dev/null 2>&1 || declare -F copyet >/dev/null 2>&1; then
        printf 'HOST_PYET_FN=present\n'
    else
        printf 'HOST_PYET_FN=absent\n'
    fi
} > "$log"

if [ "${MOCK_SIMULATE_SHIM_EXIT:-0}" = "1" ] && [ "${1:-}" = "run" ]; then
    # Extract host shim dir from APPTAINER_BIND (last entry host:container)
    last_bind="${APPTAINER_BIND##*,}"
    host_shim_dir="${last_bind%%:*}"
    # Spawn a subshell simulating the container shell and invoke the bound pyet exit shim
    bash -c "\"$host_shim_dir/pyet\" active >> '$log'; \"$host_shim_dir/pyet\" exit; echo SHOULD_NOT_REACH >> '$log'"
    exit $?
fi
exit 0
EOF
chmod +x "$MOCK_BIN/apptainer"

cat > "$MOD_ROOT/pt_sif.copyet" <<EOF
[meta]
schema = 1
type = apptainer
tags = gpu, ml

[runtime]
provider = local
source = ${MOCK_BIN}/apptainer
manager = apptainer
env_path = ${SIF_FILE}

[flags]
--bind "/my data:/data"

[info]
Mock PyTorch Apptainer image.
EOF

cat > "$MOD_ROOT/pt_rocm_explicit.copyet" <<EOF
[meta]
schema = 1
type = apptainer

[runtime]
provider = local
source = ${MOCK_BIN}/apptainer
manager = apptainer
env_path = ${SIF_FILE}

[flags]
--rocm
EOF

cat > "$MOD_ROOT/pt_nv_explicit.copyet" <<EOF
[meta]
schema = 1
type = apptainer

[runtime]
provider = local
source = ${MOCK_BIN}/apptainer
manager = apptainer
env_path = ${SIF_FILE}

[flags]
--nv
EOF

# --- 1. Batch mode, bin/pyet-run transparency, TMPDIR guardrails, and unload ---

test_batch_and_pyet_run() {
    local app_log="$TMP_ROOT/batch_app.log"
    local fake_tmp="$TMP_ROOT/cfg_tmp"
    local fake_cache="$TMP_ROOT/cfg_cache"

    local out
    out="$(HOME="$FIX_HOME" \
        MOCK_APP_LOG="$app_log" \
        COPYET_APPTAINER_TMPDIR="$fake_tmp" \
        COPYET_APPTAINER_CACHEDIR="$fake_cache" \
        COPYET_MOCK_KFD_PATH="$TMP_ROOT/no_kfd" \
        bash --noprofile --norc -c "
            unset CUDA_VISIBLE_DEVICES ROCR_VISIBLE_DEVICES SLURM_JOB_GPUS APPTAINER_TMPDIR APPTAINER_CACHEDIR
            source '$REPO_ROOT/init/profile.sh'

            # Before load: pyet-run must fail loudly with rc=1
            pyet-run echo hi >/dev/null 2>&1 && echo 'PRE_RC=0' || echo \"PRE_RC=\$?\"

            # Load in non-interactive batch mode with NVIDIA GPU allocated
            export CUDA_VISIBLE_DEVICES=0
            pyet --no-color load pt_sif
            pyet --no-color active

            # Empty args to pyet-run must fail with rc=2
            pyet-run >/dev/null 2>&1 && echo 'EMPTY_RC=0' || echo \"EMPTY_RC=\$?\"

            # Invoke via env (simulates direct execvp like srun/mpirun!) with per-job COPYET_CONTAINER_FLAGS
            # and container command flags (--help, --bind) that must pass through transparently
            COPYET_CONTAINER_FLAGS='--bind \"/work dir:/work\" --nv' env pyet-run python train.py --help --epochs 10
            echo \"RUN_RC=\$?\"

            # Bad quote in COPYET_CONTAINER_FLAGS fails cleanly with rc=2
            COPYET_CONTAINER_FLAGS='--bind \"/unterminated' pyet-run echo hi >/dev/null 2>&1 && echo 'BADQ_RC=0' || echo \"BADQ_RC=\$?\"

            # Unload clears container state and restores APPTAINER_TMPDIR/CACHEDIR
            pyet --no-color unload
            echo \"POST_TMP=\${APPTAINER_TMPDIR:-<unset>}\"
            echo \"POST_CACHE=\${APPTAINER_CACHEDIR:-<unset>}\"
            pyet-run echo hi >/dev/null 2>&1 && echo 'POST_RC=0' || echo \"POST_RC=\$?\"
        ")"

    local log_txt
    log_txt="$(cat "$app_log")"

    assert_contains "$out" "PRE_RC=1" "pyet-run exits 1 when no container module is loaded"
    assert_contains "$out" "Batch runner  : pyet-run -> ${SIF_FILE}" "pyet active displays pyet-run batch runner"
    assert_contains "$out" "EMPTY_RC=2" "pyet-run exits 2 when called without command args"
    assert_contains "$out" "RUN_RC=0" "env pyet-run (execvp) succeeds cleanly"
    assert_contains "$out" "BADQ_RC=2" "pyet-run exits 2 on unterminated quote in COPYET_CONTAINER_FLAGS"
    assert_contains "$out" "POST_TMP=<unset>" "unload restores prior unset APPTAINER_TMPDIR"
    assert_contains "$out" "POST_CACHE=<unset>" "unload restores prior unset APPTAINER_CACHEDIR"
    assert_contains "$out" "POST_RC=1" "pyet-run fails after unload"

    assert_contains "$log_txt" "ARGV: [exec] [--bind] [/my data:/data] [--nv] [--bind] [/work dir:/work] [${SIF_FILE}] [python] [train.py] [--help] [--epochs] [10]" \
        "pyet-run passes quoted binds, deduplicated --nv, image, and transparent inner args to apptainer exec"
    assert_contains "$log_txt" "APPTAINER_TMPDIR=${fake_tmp}" "sets APPTAINER_TMPDIR from config guardrail"
    assert_contains "$log_txt" "APPTAINER_CACHEDIR=${fake_cache}" "sets APPTAINER_CACHEDIR from config guardrail"
}

# --- 2. GPU detection: AMD, Slurm fallback, conflict warning, and dedup ---

test_gpu_detection_and_conflicts() {
    local app_log="$TMP_ROOT/gpu_app.log"

    # Case A: AMD ROCm via mock /dev/kfd
    local mock_kfd="$TMP_ROOT/mock_kfd"
    touch "$mock_kfd"
    HOME="$FIX_HOME" MOCK_APP_LOG="$app_log" COPYET_MOCK_KFD_PATH="$mock_kfd" \
        bash --noprofile --norc -c "
            unset CUDA_VISIBLE_DEVICES ROCR_VISIBLE_DEVICES SLURM_JOB_GPUS
            source '$REPO_ROOT/init/profile.sh'
            pyet --no-color load --batch pt_sif >/dev/null
            pyet-run true
        "
    assert_contains "$(cat "$app_log")" "[--rocm]" "auto-detects AMD GPU via /dev/kfd -> --rocm"

    # Case B: Slurm GPU fallback (SLURM_JOB_GPUS=0 without CUDA_VISIBLE_DEVICES)
    HOME="$FIX_HOME" MOCK_APP_LOG="$app_log" COPYET_MOCK_KFD_PATH="$TMP_ROOT/no_kfd" \
        bash --noprofile --norc -c "
            unset CUDA_VISIBLE_DEVICES ROCR_VISIBLE_DEVICES
            export SLURM_JOB_GPUS=0
            source '$REPO_ROOT/init/profile.sh'
            pyet --no-color load --batch pt_sif >/dev/null
            pyet-run true
        "
    assert_contains "$(cat "$app_log")" "[--nv]" "auto-detects GPU via SLURM_JOB_GPUS -> --nv"

    # Case C: Conflict warning (explicit --rocm while NVIDIA GPU detected)
    local conflict_err
    conflict_err="$(HOME="$FIX_HOME" MOCK_APP_LOG="$app_log" COPYET_MOCK_KFD_PATH="$TMP_ROOT/no_kfd" \
        bash --noprofile --norc -c "
            export CUDA_VISIBLE_DEVICES=0
            unset ROCR_VISIBLE_DEVICES SLURM_JOB_GPUS
            source '$REPO_ROOT/init/profile.sh'
            pyet --no-color load --batch pt_rocm_explicit >/dev/null
            pyet-run true
        " 2>&1)"
    assert_contains "$conflict_err" "conflicts with auto-detected NVIDIA GPU" "warns on explicit --rocm vs detected NVIDIA GPU"
    assert_contains "$(cat "$app_log")" "[--rocm]" "keeps explicit --rocm on conflict"
    assert_not_contains "$(cat "$app_log")" "[--nv]" "does not append conflicting --nv"

    # Case D: Dedup explicit --nv when NVIDIA GPU also detected
    HOME="$FIX_HOME" MOCK_APP_LOG="$app_log" COPYET_MOCK_KFD_PATH="$TMP_ROOT/no_kfd" \
        bash --noprofile --norc -c "
            export CUDA_VISIBLE_DEVICES=0
            source '$REPO_ROOT/init/profile.sh'
            pyet --no-color load --batch pt_nv_explicit >/dev/null
            pyet-run true
        "
    local nv_count
    nv_count="$(grep -o '\[--nv\]' "$app_log" | wc -l)"
    assert_eq "$nv_count" "1" "deduplicates --nv when already present in [flags]"
}

# --- 3. Interactive mode: trap preservation, non-clobbering binds, extra prompt, shim exit ---

test_interactive_mode_traps_and_shim() {
    local app_log="$TMP_ROOT/inter_app.log"
    local shim_parent="$TMP_ROOT/shim_tmp"
    mkdir -p "$shim_parent"

    local out
    out="$(HOME="$FIX_HOME" \
        TMPDIR="$shim_parent" \
        MOCK_APP_LOG="$app_log" \
        MOCK_SIMULATE_SHIM_EXIT=1 \
        COPYET_FORCE_INTERACTIVE=1 \
        COPYET_MOCK_KFD_PATH="$TMP_ROOT/no_kfd" \
        bash --noprofile --norc -c "
            unset CUDA_VISIBLE_DEVICES ROCR_VISIBLE_DEVICES SLURM_JOB_GPUS
            source '$REPO_ROOT/init/profile.sh'
            export APPTAINER_BIND='/existing:/existing'
            trap \"echo 'caller int trap'\" INT

            printf '%s\n' '--bind \"/extra dir:/extra\"' | pyet --no-color load pt_sif
            echo \"INTER_RC=\$?\"
            echo \"BIND_RESTORED=\${APPTAINER_BIND:-<unset>}\"
            echo \"TRAP_RESTORED=\$(trap -p INT)\"
            echo \"ACTIVE_AFTER=\${COPYET_ACTIVE_MODULE:-<unset>}\"
        ")"

    local log_txt
    log_txt="$(cat "$app_log")"

    assert_contains "$out" "INTER_RC=0" "interactive container exit via pyet exit shim maps SIGHUP -> 0"
    assert_contains "$out" "BIND_RESTORED=/existing:/existing" "restores caller APPTAINER_BIND verbatim after exit"
    assert_contains "$out" "TRAP_RESTORED=trap -- 'echo '\\''caller int trap'\\''' SIGINT" "restores caller INT trap (including quotes) verbatim without eval"
    assert_contains "$out" "ACTIVE_AFTER=<unset>" "interactive container exit cleans up host COPYET_ACTIVE_* state"

    assert_contains "$log_txt" "ARGV: [run] [--bind] [/my data:/data] [--bind] [/extra dir:/extra] [${SIF_FILE}]" \
        "interactive prompt flags merged with [flags] and passed to apptainer run"
    assert_contains "$log_txt" "APPTAINER_BIND=/existing:/existing,${shim_parent}/copyet-shim." \
        "appends shim bind without clobbering caller APPTAINER_BIND"
    assert_contains "$log_txt" "APPTAINERENV_PREPEND_PATH=/tmp/.copyet-shim" \
        "prepends container shim dir via APPTAINERENV_PREPEND_PATH"
    assert_contains "$log_txt" "APPTAINERENV_COPYET_IN_CONTAINER=1" \
        "exports APPTAINERENV_COPYET_IN_CONTAINER=1 for interactive container"
    assert_contains "$log_txt" "HOST_PYET_FN=absent" \
        "unsets exported host pyet/copyet functions before execing interactive container"
    assert_contains "$log_txt" "Inside copyet container: pt_sif" "in-container pyet active shim works"
    assert_not_contains "$log_txt" "SHOULD_NOT_REACH" "in-container pyet exit terminates container shell"

    local leftover_shims
    leftover_shims="$(find "$shim_parent" -maxdepth 1 -name 'copyet-shim.*' | wc -l)"
    assert_eq "$leftover_shims" "0" "temporary container shim directory cleaned up on exit"
}

# --- Run All ---

test_batch_and_pyet_run
test_gpu_detection_and_conflicts
test_interactive_mode_traps_and_shim

printf '  Result: %d passed, %d failed\n' "$TESTS_PASSED" "$TESTS_FAILED"
[ "$TESTS_FAILED" -eq 0 ]
