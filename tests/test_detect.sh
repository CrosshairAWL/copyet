#!/usr/bin/env bash
# M5 tests: provider scanning, "forgot creator/platform" adoption heuristics,
# and `pyet create` (create + adopt, CLI flags + interactive wizard, guardrails).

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

# --- Mock Fixtures ---

FIX_HOME="$TMP_ROOT/home"
MOCK_BIN="$TMP_ROOT/mock_bin"
GLOBAL_PREFIX="$TMP_ROOT/global"
mkdir -p "$FIX_HOME/.local/bin" "$FIX_HOME/miniforge3/bin" "$MOCK_BIN" "$GLOBAL_PREFIX/modules/core" "$GLOBAL_PREFIX/modules/bio"

# Mock local miniforge3 (mamba + conda)
cat > "$FIX_HOME/miniforge3/bin/mamba" <<'EOF'
#!/usr/bin/env bash
if [ "${1:-}" = "create" ]; then
    orig_args="$*"
    if [ "${MOCK_FORCE_TOS_ERR:-0}" = "1" ] && [[ "$orig_args" != *"--override-channels"* ]]; then
        printf 'CondaToSNonInteractiveError: Terms of Service have not been accepted\n' >&2
        exit 1
    fi
    target=""
    while [ "$#" -gt 0 ]; do
        if [ "$1" = "-p" ]; then target="$2"; shift 2; continue; fi
        shift
    done
    mkdir -p "$target/conda-meta"
    printf '# cmd: %s/bin/mamba %s\n' "$HOME/miniforge3" "$orig_args" > "$target/conda-meta/history"
    exit 0
fi
exit 0
EOF
cp "$FIX_HOME/miniforge3/bin/mamba" "$FIX_HOME/miniforge3/bin/conda"
chmod +x "$FIX_HOME/miniforge3/bin/mamba" "$FIX_HOME/miniforge3/bin/conda"

# Mock local micromamba
cat > "$FIX_HOME/.local/bin/micromamba" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
chmod +x "$FIX_HOME/.local/bin/micromamba"

# Mock python3 in MOCK_BIN
cat > "$MOCK_BIN/python3" <<'EOF'
#!/usr/bin/env bash
if [ "${1:-}" = "--version" ]; then
    printf 'Python 3.11.5\n'
    exit 0
fi
if [ "${1:-}" = "-m" ] && [ "${2:-}" = "venv" ] && [ -n "${3:-}" ]; then
    mkdir -p "$3/bin"
    printf 'home = %s\nversion = 3.11.5\n' "$(dirname -- "$0")" > "$3/pyvenv.cfg"
    printf 'VIRTUAL_ENV="%s"\nexport VIRTUAL_ENV\ndeactivate(){ unset VIRTUAL_ENV; }\n' "$3" > "$3/bin/activate"
    exit 0
fi
exit 0
EOF
chmod +x "$MOCK_BIN/python3"

# Mock apptainer in MOCK_BIN
cat > "$MOCK_BIN/apptainer" <<'EOF'
#!/usr/bin/env bash
if [ "${1:-}" = "pull" ] && [ -n "${2:-}" ] && [ -n "${3:-}" ]; then
    printf '#!/usr/bin/env run-singularity\nSIF_MAGIC pulled from %s (TMP=%s)\n' "$3" "${APPTAINER_TMPDIR:-}" > "$2"
    exit 0
fi
exit 0
EOF
chmod +x "$MOCK_BIN/apptainer"

# Mock Lmod script (emits `module -t avail` to stderr just like real Lmod!)
LMOD_MOCK="$TMP_ROOT/lmod_mock.sh"
cat > "$LMOD_MOCK" <<EOF
module() {
    case "\${1:-}" in
        -t)
            if [ "\${2:-}" = "avail" ]; then
                cat >&2 <<'AVAIL'
/shared/apps/modules/all:
Anaconda3/2025.06-1
Python/3.11.5
Apptainer/1.4.2
CUDA/12.4.0
AVAIL
                return 0
            fi
            ;;
        show)
            case "\${2:-}" in
                Anaconda3/2025.06-1)
                    echo 'prepend_path("PATH","/shared/apps/Anaconda3/2025.06-1/bin")' >&2
                    ;;
                Python/3.11.5)
                    echo 'prepend_path("PATH","/shared/apps/Python/3.11.5/bin")' >&2
                    ;;
            esac
            return 0
            ;;
        load)
            if [ "\${2:-}" = "Anaconda3/2025.06-1" ]; then
                export PATH="${FIX_HOME}/miniforge3/bin:\$PATH"
            fi
            if [ "\${2:-}" = "Python/3.11.5" ]; then
                export PATH="${MOCK_BIN}:\$PATH"
            fi
            return 0
            ;;
    esac
}
EOF

# Existing envs/images to adopt
ADOPT_CONDA_LOCAL="$TMP_ROOT/old_envs/exp01"
mkdir -p "$ADOPT_CONDA_LOCAL/conda-meta"
printf '# cmd: %s/miniforge3/bin/mamba create -p %s python=3.11\n' "$FIX_HOME" "$ADOPT_CONDA_LOCAL" > "$ADOPT_CONDA_LOCAL/conda-meta/history"

ADOPT_CONDA_LMOD="$TMP_ROOT/old_envs/eb_conda"
mkdir -p "$ADOPT_CONDA_LMOD/conda-meta"
printf '# cmd: /shared/apps/Anaconda3/2025.06-1/bin/conda create -p %s\n' "$ADOPT_CONDA_LMOD" > "$ADOPT_CONDA_LMOD/conda-meta/history"

ADOPT_CONDA_MISSING="$TMP_ROOT/old_envs/orphan_conda"
mkdir -p "$ADOPT_CONDA_MISSING/conda-meta"
printf '# cmd: /deleted/old_miniconda/bin/conda create -p %s\n' "$ADOPT_CONDA_MISSING" > "$ADOPT_CONDA_MISSING/conda-meta/history"

ADOPT_VENV_SYS="$TMP_ROOT/old_venvs/sys_v"
mkdir -p "$ADOPT_VENV_SYS/bin"
printf 'home = /usr/bin\nversion = 3.11.2\n' > "$ADOPT_VENV_SYS/pyvenv.cfg"
printf '# activate\n' > "$ADOPT_VENV_SYS/bin/activate"

ADOPT_VENV_LMOD="$TMP_ROOT/old_venvs/lmod_v"
mkdir -p "$ADOPT_VENV_LMOD/bin"
printf 'home = /shared/apps/Python/3.11.5/bin\nversion = 3.11.5\n' > "$ADOPT_VENV_LMOD/pyvenv.cfg"
printf '# activate\n' > "$ADOPT_VENV_LMOD/bin/activate"

ADOPT_SIF_NOEXT="$TMP_ROOT/old_images/af2_image"
mkdir -p "$TMP_ROOT/old_images"
printf '#!/usr/bin/env run-singularity\nSIF_MAGIC mock binary\n' > "$ADOPT_SIF_NOEXT"

# --- 1. Provider scanning across PATH, Lmod, and local roots ---

test_provider_scanning() {
    local out
    out="$(HOME="$FIX_HOME" PATH="${MOCK_BIN}:/usr/bin:/bin" \
        bash --noprofile --norc -c "
            source '$LMOD_MOCK'
            source '$REPO_ROOT/lib/providers/detect.sh'

            __copyet_detect_conda_providers
            printf 'CONDA:%s\n' \"\${__COPYET_DET_LABELS[@]}\"

            __copyet_detect_python_providers
            printf 'PY:%s\n' \"\${__COPYET_DET_LABELS[@]}\"

            __copyet_detect_container_providers
            printf 'CONT:%s\n' \"\${__COPYET_DET_LABELS[@]}\"
        ")"

    assert_contains "$out" "CONDA:lmod (Anaconda3/2025.06-1) [conda]" "scans Lmod Conda modules from module -t avail stderr"
    assert_contains "$out" "CONDA:local (${FIX_HOME}/miniforge3) [mamba]" "scans ~/miniforge3 local mamba root"
    assert_contains "$out" "CONDA:local (${FIX_HOME}/.local/bin/micromamba) [micromamba]" "scans ~/.local/bin/micromamba"
    assert_contains "$out" "PY:system (${MOCK_BIN}/python3 — Python 3.11.5) [venv]" "displays Python version alongside system/local python3 provider"
    assert_contains "$out" "PY:lmod (Python/3.11.5) [venv]" "scans Lmod Python module"
    assert_contains "$out" "CONT:system (${MOCK_BIN}/apptainer) [apptainer]" "scans PATH apptainer"
    assert_contains "$out" "CONT:lmod (Apptainer/1.4.2) [apptainer]" "scans Lmod Apptainer module"

    # Loaded Lmod Conda on PATH must NOT be duplicated as a system provider
    local fake_eb_conda="$TMP_ROOT/shared/apps/easybuild/Anaconda3/2025.06-1/bin"
    mkdir -p "$fake_eb_conda"
    printf '#!/usr/bin/env bash\nexit 0\n' > "$fake_eb_conda/conda"
    chmod +x "$fake_eb_conda/conda"
    local dedup_out
    dedup_out="$(HOME="$FIX_HOME" PATH="${fake_eb_conda}:${MOCK_BIN}:/usr/bin:/bin" \
        bash --noprofile --norc -c "
            source '$LMOD_MOCK'
            source '$REPO_ROOT/lib/providers/detect.sh'
            __copyet_detect_conda_providers
            printf 'CONDA:%s\n' \"\${__COPYET_DET_LABELS[@]}\"
        ")"
    assert_contains "$dedup_out" "CONDA:lmod (Anaconda3/2025.06-1) [conda]" "keeps Lmod Anaconda3 provider when loaded on PATH"
    if [[ "$dedup_out" != *"system ("*"Anaconda3/2025.06-1"* ]]; then
        pass "suppresses duplicate system provider for loaded Lmod Anaconda3"
    else
        fail "duplicated loaded Lmod Anaconda3 as system provider: $dedup_out"
    fi

    # Newest-first sorting per software family (families alphabetical, versions descending)
    local sort_out=""
    sort_out="$(HOME="$FIX_HOME" PATH="/usr/bin:/bin" \
        bash --noprofile --norc -c "
            module() {
                if [ \"\${1:-}\" = \"-t\" ] && [ \"\${2:-}\" = \"avail\" ]; then
                    cat >&2 <<'AVAIL'
/shared/apps/modules/all:
Anaconda3/2024.02-1
Anaconda3/2024.06-1
Anaconda3/2025.06-1
Mamba/23.11.0-0
AVAIL
                    return 0
                fi
                return 0
            }
            source '$REPO_ROOT/lib/providers/detect.sh'
            __copyet_detect_lmod_matching 'conda|anaconda|mamba'
            printf '%s\n' \"\${__COPYET_DET_LMOD_MATCHES[@]}\"
        ")"
    local expected_order=$'Anaconda3/2025.06-1\nAnaconda3/2024.06-1\nAnaconda3/2024.02-1\nMamba/23.11.0-0'
    assert_eq "$sort_out" "$expected_order" "sorts Lmod providers alphabetically by family and newest-first within each family"
}

# --- 2. Forgotten creator/platform adoption heuristics ---

test_adoption_heuristics() {
    local out
    out="$(HOME="$FIX_HOME" PATH="${MOCK_BIN}:/usr/bin:/bin" \
        bash --noprofile --norc -c "
            source '$LMOD_MOCK'
            source '$REPO_ROOT/lib/providers/detect.sh'

            __copyet_detect_adopt_target '$ADOPT_CONDA_LOCAL'
            echo \"C_LOCAL=\$__COPYET_ADOPT_TYPE|\$__COPYET_ADOPT_PROVIDER|\$__COPYET_ADOPT_SOURCE|\$__COPYET_ADOPT_MANAGER|\$__COPYET_ADOPT_AMBIGUOUS\"

            __copyet_detect_adopt_target '$ADOPT_CONDA_LMOD'
            echo \"C_LMOD=\$__COPYET_ADOPT_TYPE|\$__COPYET_ADOPT_PROVIDER|\$__COPYET_ADOPT_SOURCE|\$__COPYET_ADOPT_MANAGER|\$__COPYET_ADOPT_AMBIGUOUS\"

            __copyet_detect_adopt_target '$ADOPT_CONDA_MISSING'
            echo \"C_MISS=\$__COPYET_ADOPT_TYPE|\$__COPYET_ADOPT_AMBIGUOUS|\$__COPYET_ADOPT_PROVIDER\"

            __copyet_detect_adopt_target '$ADOPT_VENV_SYS'
            echo \"V_SYS=\$__COPYET_ADOPT_TYPE|\$__COPYET_ADOPT_PROVIDER|\$__COPYET_ADOPT_MANAGER|\$__COPYET_ADOPT_AMBIGUOUS\"

            __copyet_detect_adopt_target '$ADOPT_VENV_LMOD'
            echo \"V_LMOD=\$__COPYET_ADOPT_TYPE|\$__COPYET_ADOPT_PROVIDER|\$__COPYET_ADOPT_SOURCE|\$__COPYET_ADOPT_AMBIGUOUS\"

            __copyet_detect_adopt_target '$ADOPT_SIF_NOEXT'
            echo \"SIF=\$__COPYET_ADOPT_TYPE|\$__COPYET_ADOPT_MANAGER|\$__COPYET_ADOPT_AMBIGUOUS\"

            __copyet_detect_adopt_target 'nvidia/pytorch:24.08' || echo \"PHASE2=\$__COPYET_ADOPT_HINT\"
        ")"

    assert_contains "$out" "C_LOCAL=conda|local|${FIX_HOME}/miniforge3|mamba|0" "infers local miniforge3 mamba from conda-meta/history"
    assert_contains "$out" "C_LMOD=conda|lmod|Anaconda3/2025.06-1|conda|0" "matches Lmod Anaconda3 module from conda-meta/history"
    assert_contains "$out" "C_MISS=conda|1|" "flags missing original Conda root as ambiguous and proposes working provider"
    assert_contains "$out" "V_SYS=venv|system|venv|0" "infers system Python from pyvenv.cfg"
    assert_contains "$out" "V_LMOD=venv|lmod|Python/3.11.5|0" "matches Lmod Python module from pyvenv.cfg home"
    assert_contains "$out" "SIF=apptainer|apptainer|0" "identifies SIF magic header even without .sif extension"
    assert_contains "$out" "PHASE2=Non-file image reference 'nvidia/pytorch:24.08' (Docker/Podman adoption is reserved for Phase 2)" "reports Phase 2 reservation for repo:tag refs"
}

# --- 3. create CLI (create + adopt + global + guardrails) ---

test_create_cli() {
    local out
    out="$(HOME="$FIX_HOME" \
        COPYET_GLOBAL_PREFIX="$GLOBAL_PREFIX" \
        COPYET_APPTAINER_TMPDIR="$TMP_ROOT/app_tmp" \
        PATH="${MOCK_BIN}:${FIX_HOME}/miniforge3/bin:/usr/bin:/bin" \
        SLURM_JOB_ID=111 \
        bash --noprofile --norc -c "
            source '$LMOD_MOCK'
            source '$REPO_ROOT/init/profile.sh'

            # 1. Create Conda env + default symlink + --channel / --override-channels
            pyet --no-color create --mode create --type conda --name pytorch/2.4-cuda12.4 \
                --provider lmod --source Anaconda3/2025.06-1 --manager conda \
                --python 3.11 --channel conda-forge --override-channels \
                --lmod CUDA/12.4.0 --tags gpu,cuda12 --info 'PyTorch 2.4 GPU' --set-default
            pyet --no-color info pytorch

            # 2. Create Python Venv
            pyet --no-color create --mode create --type venv --name tools/postproc \
                --provider local --source '${MOCK_BIN}/python3'

            # 3. Pull Apptainer image into default image dir
            pyet --no-color create --mode create --type apptainer --name bio/blast-2.15 \
                --uri docker://ncbi/blast:2.15.0 --flag '--bind /data:/data'

            # 4. Adopt into global category (bio) with --set-default
            pyet --no-color create --mode adopt --path '$ADOPT_SIF_NOEXT' \
                --name alphafold/2.3.2 --global bio --set-default --tags bio,gpu

            # 5. Guardrails: reserved CLI subcommand name rejected
            pyet --no-color create --mode adopt --path '$ADOPT_VENV_SYS' --name list >/dev/null 2>&1 \
                && echo 'RES_RC=0' || echo \"RES_RC=\$?\"

            # 6. Guardrails: flat + folder collision rejected (pytorch/ exists -> flat pytorch blocked)
            pyet --no-color create --mode adopt --path '$ADOPT_VENV_SYS' --name pytorch >/dev/null 2>&1 \
                && echo 'COL_RC=0' || echo \"COL_RC=\$?\"

            # 7. Guardrails: overwrite refused without --force
            pyet --no-color create --mode adopt --path '$ADOPT_VENV_SYS' --name tools/postproc >/dev/null 2>&1 \
                && echo 'OVR_RC=0' || echo \"OVR_RC=\$?\"
        ")"

    assert_contains "$out" "Module created: ${FIX_HOME}/.local/share/copyet/modules/pytorch/2.4-cuda12.4.copyet" "create created versioned Conda module"
    assert_eq "$(readlink "${FIX_HOME}/.local/share/copyet/modules/pytorch/default")" "2.4-cuda12.4.copyet" "create --set-default created default symlink"
    if [ -d "${FIX_HOME}/.conda/envs/pytorch_2.4-cuda12.4/conda-meta" ]; then
        pass "create built Conda env in default COPYET_DEFAULT_CONDA_ENV_DIR (~/.conda/envs)"
    else
        fail "missing created Conda env in ~/.conda/envs"
    fi
    assert_contains "$(cat "${FIX_HOME}/.conda/envs/pytorch_2.4-cuda12.4/conda-meta/history")" "--override-channels -c conda-forge" "create forwards --override-channels and --channel to conda create"
    assert_contains "$out" "Lmod deps     : CUDA/12.4.0" "generated .copyet parses cleanly in pyet info"
    if [ -f "${FIX_HOME}/copyet-envs/tools_postproc/pyvenv.cfg" ]; then
        pass "create built Python venv in default dir"
    else
        fail "missing created venv"
    fi
    if [ -f "${FIX_HOME}/copyet-images/bio_blast-2.15.sif" ]; then
        pass "create pulled Apptainer .sif into default image dir"
    else
        fail "missing pulled sif"
    fi
    assert_contains "$(cat "${FIX_HOME}/copyet-images/bio_blast-2.15.sif")" "TMP=${TMP_ROOT}/app_tmp" "Apptainer pull respected COPYET_APPTAINER_TMPDIR guardrail"
    if [ -f "${GLOBAL_PREFIX}/modules/bio/alphafold/2.3.2.copyet" ]; then
        pass "create --global bio wrote module into global bio category"
    else
        fail "missing global bio module"
    fi
    assert_eq "$(readlink "${GLOBAL_PREFIX}/modules/bio/alphafold/default")" "2.3.2.copyet" "create --global --set-default created global default symlink"
    assert_contains "$out" "RES_RC=2" "create rejects reserved CLI subcommand name 'list'"
    assert_contains "$out" "COL_RC=1" "create rejects flat + versioned folder collision"
    assert_contains "$out" "OVR_RC=1" "create refuses overwrite without --force"
}

# --- 4. Interactive wizard (Option A 2x2 menu, global scope picker, conda defaults, ToS recovery) ---

test_create_interactive_wizard() {
    local out
    # Option A (3): Adopt existing Python env (+ Review & Confirm step)
    out="$(HOME="$FIX_HOME" PATH="${MOCK_BIN}:/usr/bin:/bin" \
        bash --noprofile --norc -c "
            source '$LMOD_MOCK'
            source '$REPO_ROOT/init/profile.sh'
            printf '3\n%s\ny\nexp/01\nml, cpu\nLegacy experiment env\ny\n1\n' '$ADOPT_CONDA_LOCAL' | pyet --no-color create
        ")"

    assert_contains "$out" "| pyet create ---" "wizard displays bordered splash card"
    assert_contains "$out" "| Path: pyet create > User" "wizard displays breadcrumb path"
    assert_contains "$out" "(0) Back   (Ctrl-C) Cancel" "wizard displays unified Back/Cancel footer"
    assert_contains "$out" "What would you like to do?" "wizard starts with Option A 2x2 menu"
    assert_contains "$out" "Detected target  : conda" "wizard displays detected target type"
    assert_contains "$out" "Matched provider : local (${FIX_HOME}/miniforge3) [mamba]" "wizard displays matched local mamba provider"
    assert_contains "$out" "Review & Confirm" "wizard shows Review & Confirm step before creating"
    assert_contains "$out" "Module created: ${FIX_HOME}/.local/share/copyet/modules/exp/01.copyet" "wizard writes module file"
    assert_contains "$out" "| Ready to Use ---" "wizard prints Ready to Use activation box"
    assert_contains "$out" "pyet load exp/01" "Ready to Use box displays pyet load command"
    assert_contains "$out" "pyet manage edit exp/01" "Ready to Use box points to manage edit for customization"
    assert_eq "$(readlink "${FIX_HOME}/.local/share/copyet/modules/exp/default")" "01.copyet" "wizard sets default symlink when confirmed"

    # Option A (1) Create new Python env -> (1) Conda -> blank Enter rejected (no default provider!) -> provider 1 ->
    # default Python (latest) -> default channel (conda-forge) -> existing 'exp/01' rejected -> 'wizconda/1.0' -> default path -> Review (1)
    local cout
    cout="$(HOME="$FIX_HOME" PATH="${MOCK_BIN}:${FIX_HOME}/miniforge3/bin:/usr/bin:/bin" SLURM_JOB_ID=111 \
        bash --noprofile --norc -c "
            source '$LMOD_MOCK'
            source '$REPO_ROOT/init/profile.sh'
            printf '1\n1\n\n1\n\n\nexp/01\nwizconda/1.0\n1\nml\nWizard conda env\ny\n1\n' | pyet --no-color create
        " 2>&1)"
    assert_contains "$cout" "Select Python environment type:" "Option A (1) asks Conda vs Venv"
    assert_contains "$cout" "Selection required:" "provider picker has no default and re-prompts on blank Enter"
    assert_contains "$cout" "Tip: Match Python to the packages you plan to install" "wizard shows Python version compatibility tip"
    assert_contains "$cout" "| Existing modules (" "wizard displays vertical existing modules header with count"
    assert_contains "$cout" "|   exp/01 (D)" "wizard lists existing user module on its own indented line"
    assert_contains "$cout" "[venv]" "wizard displays runtime badge next to existing module"
    assert_contains "$cout" "Module 'exp/01' already exists" "wizard catches existing module name immediately and re-prompts"
    assert_contains "$cout" "(1) Default: ~/.conda/envs/wizconda_1.0" "wizard offers explicit Default vs Custom storage choice"
    assert_contains "$cout" "Use 'pyet load' (not 'conda activate')" "Ready to Use box warns to use pyet load instead of conda activate"
    if [ -d "${FIX_HOME}/.conda/envs/wizconda_1.0/conda-meta" ]; then
        pass "wizard created Conda env in ~/.conda/envs"
    else
        fail "wizard missing Conda env in ~/.conda/envs"
    fi
    assert_contains "$(cat "${FIX_HOME}/.conda/envs/wizconda_1.0/conda-meta/history")" "--override-channels -c conda-forge python" "wizard defaults to conda-forge and latest python"

    # Interactive ToS recovery: Option A (1) -> (1) Conda -> provider 1 -> 3.12 -> provider defaults (2) -> Review (1) -> retry with conda-forge (1)
    local tout
    tout="$(HOME="$FIX_HOME" MOCK_FORCE_TOS_ERR=1 PATH="${MOCK_BIN}:${FIX_HOME}/miniforge3/bin:/usr/bin:/bin" SLURM_JOB_ID=111 \
        bash --noprofile --norc -c "
            source '$LMOD_MOCK'
            source '$REPO_ROOT/init/profile.sh'
            printf '1\n1\n1\n3.12\n2\nwiztos/1.0\n1\n\n\nn\n1\n1\n' | pyet --no-color create
        " 2>&1)"
    assert_contains "$tout" "Retry with conda-forge" "wizard detects CondaToSNonInteractiveError and offers recovery"
    if [ -d "${FIX_HOME}/.conda/envs/wiztos_1.0/conda-meta" ]; then
        pass "ToS recovery retried cleanly with conda-forge and created env"
    else
        fail "ToS recovery failed to create env"
    fi

    # Unmanaged Python & container discovery + numbered adopt picker
    mkdir -p "${FIX_HOME}/.conda/envs/unmanaged_conda/conda-meta"
    printf '# cmd: %s/miniforge3/bin/mamba create -n unmanaged_conda python=3.11\n' "$FIX_HOME" \
        > "${FIX_HOME}/.conda/envs/unmanaged_conda/conda-meta/history"
    mkdir -p "${FIX_HOME}/.conda"
    printf '%s/miniforge3\n%s/.conda/envs/unmanaged_conda\n' "$FIX_HOME" "$FIX_HOME" \
        > "${FIX_HOME}/.conda/environments.txt"
    mkdir -p "${FIX_HOME}/venvs/unmanaged_venv/bin"
    printf 'home = /usr/bin\nversion = 3.12.1\n' > "${FIX_HOME}/venvs/unmanaged_venv/pyvenv.cfg"
    : > "${FIX_HOME}/venvs/unmanaged_venv/bin/activate"

    local pick_py_out
    pick_py_out="$(HOME="$FIX_HOME" PATH="${MOCK_BIN}:${FIX_HOME}/miniforge3/bin:/usr/bin:/bin" \
        bash --noprofile --norc -c "
            source '$LMOD_MOCK'
            source '$REPO_ROOT/init/profile.sh'
            printf '3\n1\ny\nadopted-unmanaged/1.0\nml\nPicked from list\ny\n1\n' | pyet --no-color create
        " 2>&1)"
    local tilde='~'
    assert_contains "$pick_py_out" "Unmanaged Python environments found:" "adopt lists unmanaged Python environments"
    assert_contains "$pick_py_out" "${tilde}/.conda/envs/unmanaged_conda  [conda]" "adopt picker includes unmanaged Conda env"
    assert_contains "$pick_py_out" "${tilde}/venvs/unmanaged_venv  [venv]" "adopt picker includes unmanaged Python venv"
    assert_contains "$pick_py_out" "(c) Enter custom path manually" "adopt picker offers fixed (c) manual path fallback"
    if [[ "$pick_py_out" != *"wizconda_1.0"* ]] && [[ "$pick_py_out" != *"${tilde}/miniforge3  [conda]"* ]]; then
        pass "adopt picker filters out already-managed envs and base Conda root"
    else
        fail "adopt picker leaked managed env or base root: $pick_py_out"
    fi
    if [ -f "${FIX_HOME}/.local/share/copyet/modules/adopted-unmanaged/1.0.copyet" ]; then
        pass "selecting numbered unmanaged Python env created module"
    else
        fail "selecting numbered unmanaged Python env did not write module"
    fi

    # Unmanaged container (.sif) discovery + numbered adopt picker (Option A (4))
    mkdir -p "${FIX_HOME}/containers"
    printf '#!/usr/bin/env run-singularity\nSIF_MAGIC_PAYLOAD\n' > "${FIX_HOME}/containers/unmanaged_tf.sif"
    local pick_img_out
    pick_img_out="$(HOME="$FIX_HOME" PATH="${MOCK_BIN}:/usr/bin:/bin" \
        bash --noprofile --norc -c "
            source '$LMOD_MOCK'
            source '$REPO_ROOT/init/profile.sh'
            printf '4\n1\ny\ntf-adopted/1.0\ngpu\nAdopted SIF\ny\n1\n' | pyet --no-color create
        " 2>&1)"
    assert_contains "$pick_img_out" "Unmanaged container images found:" "container adopt lists unmanaged .sif files"
    assert_contains "$pick_img_out" "${tilde}/containers/unmanaged_tf.sif  [apptainer]" "container adopt picker includes unmanaged .sif"
    if [ -f "${FIX_HOME}/.local/share/copyet/modules/tf-adopted/1.0.copyet" ]; then
        pass "selecting numbered unmanaged .sif created module"
    else
        fail "selecting numbered unmanaged .sif did not write module"
    fi

    # Top-level Exit (0) and empty-Enter adopt cancel return 0 cleanly
    local exit_out="" exit_rc=0
    set +e
    exit_out="$(HOME="$FIX_HOME" bash --noprofile --norc -c "
        source '$REPO_ROOT/init/profile.sh'
        printf '0\n' | pyet --no-color create
    " 2>&1)"
    exit_rc=$?
    set -e
    assert_eq "$exit_rc" "0" "create top-level (0) Exit returns 0 cleanly"
    assert_contains "$exit_out" "(0) Exit" "create action menu shows (0) Exit"

    local cancel_out="" cancel_rc=0
    set +e
    cancel_out="$(HOME="$FIX_HOME" bash --noprofile --norc -c "
        source '$REPO_ROOT/init/profile.sh'
        printf '4\n\n' | pyet --no-color create
    " 2>&1)"
    cancel_rc=$?
    set -e
    assert_eq "$cancel_rc" "0" "adopt empty Enter cancels cleanly with exit 0"
    assert_contains "$cancel_out" "Cancelled." "adopt empty Enter prints Cancelled"

    # Directory-browse adopt for containers + cross-tier COPYET_MODULEPATH managed filtering
    # Make global dir read-only to verify regular users skip the Scope prompt completely
    local shared_sifs="$TMP_ROOT/shared_sifs"
    local shared_glob_mods="$TMP_ROOT/shared_glob_mods"
    mkdir -p "$shared_sifs" "$shared_glob_mods/bio" "$shared_glob_mods/core"
    printf 'SIF_A\n' > "${shared_sifs}/alpha.sif"
    printf 'SIF_B\n' > "${shared_sifs}/beta.sif"
    cat > "${shared_glob_mods}/bio/alpha.copyet" <<EOF
[meta]
schema = 1
type = apptainer

[runtime]
provider = system
source = ${MOCK_BIN}/apptainer
manager = apptainer
env_path = ${shared_sifs}/alpha.sif
EOF
    chmod 555 "$shared_glob_mods/bio" "$shared_glob_mods/core" "$shared_glob_mods"

    local dir_img_out=""
    dir_img_out="$(HOME="$FIX_HOME" COPYET_GLOBAL_MODULES_DIR="$shared_glob_mods" PATH="${MOCK_BIN}:/usr/bin:/bin" \
        bash --noprofile --norc -c "
            source '$LMOD_MOCK'
            source '$REPO_ROOT/init/profile.sh'
            printf '4\n%s\n1\ny\nbeta-img/1.0\ngpu\nPicked from folder\ny\n1\n' '$shared_sifs' | pyet --no-color create
        " 2>&1)"
    if [[ "$dir_img_out" != *"Select module scope:"* ]]; then
        pass "read-only global dir hides scope prompt for regular users"
    else
        fail "scope prompt unexpectedly shown for read-only global dir"
    fi
    assert_contains "$dir_img_out" "Unmanaged container images in ${shared_sifs}:" "entering container folder opens directory picker"
    assert_contains "$dir_img_out" "(1) beta.sif  [apptainer]" "directory picker lists unmanaged .sif file"
    assert_contains "$dir_img_out" "(1 already registered in copyet" "directory picker filters out .sif managed in another COPYET_MODULEPATH root"
    if [[ "$dir_img_out" != *"(1) alpha.sif"* ]] && [[ "$dir_img_out" != *"(2) alpha.sif"* ]]; then
        pass "already-managed alpha.sif is excluded from directory picker"
    else
        fail "already-managed alpha.sif leaked into directory picker: $dir_img_out"
    fi
    if [ -f "${FIX_HOME}/.local/share/copyet/modules/beta-img/1.0.copyet" ]; then
        pass "selecting .sif from entered directory created module"
    else
        fail "selecting .sif from entered directory did not write module"
    fi

    # Interactive Global wizard (delayed category picker + fixed `(n)` key + human-readable re-prompt):
    # Note: beta.sif was already adopted as USER-DEFINED above, so Global adopt MUST still list it
    # (while alpha.sif, already registered globally in bio/, stays hidden)!
    chmod 755 "$shared_glob_mods" "$shared_glob_mods/bio" "$shared_glob_mods/core"
    printf 'Bioinformatics\n' > "$shared_glob_mods/bio/header.txt"
    local glob_wiz_out=""
    glob_wiz_out="$(HOME="$FIX_HOME" COPYET_GLOBAL_MODULES_DIR="$shared_glob_mods" PATH="${MOCK_BIN}:/usr/bin:/bin" \
        bash --noprofile --norc -c "
            source '$LMOD_MOCK'
            source '$REPO_ROOT/init/profile.sh'
            printf '2\n4\n%s\n1\ny\nn\nuhuk uhuk\nai-ml\nAI & Machine Learning\nbeta-global/1.0\ngpu, ml\nGlobal SIF via wizard\ny\n1\n' '$shared_sifs' | pyet --no-color create
        " 2>&1)"
    assert_contains "$glob_wiz_out" "Select module scope:" "writable global dir shows scope picker"
    assert_contains "$glob_wiz_out" "(1) beta.sif  [apptainer]" "global adopt still lists target that is only registered in user-defined modules"
    assert_contains "$glob_wiz_out" "bio — Bioinformatics" "global category picker shows header.txt title"
    assert_contains "$glob_wiz_out" "(n) + Create new category" "writable global parent offers fixed (n) create new category key"
    assert_contains "$glob_wiz_out" "no spaces allowed" "invalid category name with space prints specific human-readable reason"
    assert_contains "$glob_wiz_out" "Category: ai-ml (section only — include software name below)" "module name prompt clarifies category is section only"
    if [ -f "${shared_glob_mods}/ai-ml/beta-global/1.0.copyet" ]; then
        pass "interactive global wizard created module inside new global category after re-prompt"
    else
        fail "interactive global wizard failed to write global module"
    fi
    assert_eq "$(cat "${shared_glob_mods}/ai-ml/header.txt")" "AI & Machine Learning" "new category saved header.txt title"

    # Shortcut `pyet create --global ai-ml` skips scope/category prompts and warns when adopting from $HOME
    local home_sif="${FIX_HOME}/private_test.sif"
    printf 'SIF_HOME\n' > "$home_sif"
    local short_glob_out=""
    short_glob_out="$(HOME="$FIX_HOME" COPYET_GLOBAL_MODULES_DIR="$shared_glob_mods" PATH="${MOCK_BIN}:/usr/bin:/bin" \
        bash --noprofile --norc -c "
            source '$LMOD_MOCK'
            source '$REPO_ROOT/init/profile.sh'
            printf '4\n%s\ny\nhomewarn/1.0\ntest\nWarn check\nn\n1\n' '$home_sif' | pyet --no-color create --global ai-ml
        " 2>&1)"
    if [[ "$short_glob_out" != *"Select module scope:"* ]] && [[ "$short_glob_out" != *"Select global section/category"* ]]; then
        pass "pyet create --global <cat> skips scope and category prompts"
    else
        fail "pyet create --global <cat> unexpectedly showed scope/category prompt"
    fi
    assert_contains "$short_glob_out" "inside your personal \$HOME directory" "global adopt warns when target is inside \$HOME"
    if [ -f "${shared_glob_mods}/ai-ml/homewarn/1.0.copyet" ]; then
        pass "pyet create --global <cat> wrote module to specified category"
    else
        fail "pyet create --global <cat> did not write module"
    fi

    # Delegated per-category write permission: parent & core read-only, bio writable -> shows ONLY bio (no (n) create new)
    chmod 555 "$shared_glob_mods/core" "$shared_glob_mods/ai-ml" "$shared_glob_mods"
    local deleg_out=""
    deleg_out="$(HOME="$FIX_HOME" COPYET_GLOBAL_MODULES_DIR="$shared_glob_mods" PATH="${MOCK_BIN}:/usr/bin:/bin" \
        bash --noprofile --norc -c "
            source '$LMOD_MOCK'
            source '$REPO_ROOT/init/profile.sh'
            printf '2\n4\n%s\ny\n0\n' '${shared_sifs}/beta.sif' | pyet --no-color create
        " 2>&1)"
    chmod 755 "$shared_glob_mods" "$shared_glob_mods/core" "$shared_glob_mods/ai-ml" "$shared_glob_mods/bio"
    assert_contains "$deleg_out" "bio — Bioinformatics" "delegated category admin sees writable bio category"
    if [[ "$deleg_out" != *"(n) + Create new category"* ]] && [[ "$deleg_out" != *"(1) core"* ]]; then
        pass "delegated category admin does not see read-only categories or create-new option"
    else
        fail "delegated category admin saw unexpected options: $deleg_out"
    fi

    # Directory-browse adopt for Python envs (Option A (3))
    local shared_py="$TMP_ROOT/shared_py_envs"
    mkdir -p "${shared_py}/team_conda/conda-meta" "${shared_py}/team_venv/bin"
    printf '# cmd: %s/miniforge3/bin/mamba create -p %s/team_conda python=3.11\n' "$FIX_HOME" "$shared_py" \
        > "${shared_py}/team_conda/conda-meta/history"
    printf 'home = /usr/bin\nversion = 3.11.5\n' > "${shared_py}/team_venv/pyvenv.cfg"
    : > "${shared_py}/team_venv/bin/activate"

    local dir_py_out=""
    dir_py_out="$(HOME="$FIX_HOME" PATH="${MOCK_BIN}:${FIX_HOME}/miniforge3/bin:/usr/bin:/bin" \
        bash --noprofile --norc -c "
            source '$LMOD_MOCK'
            source '$REPO_ROOT/init/profile.sh'
            printf '3\nc\n%s\n1\ny\nteam-env/1.0\nml\nPicked python env from folder\ny\n1\n' '$shared_py' | pyet --no-color create
        " 2>&1)"
    assert_contains "$dir_py_out" "Unmanaged Python environments in ${shared_py}:" "entering Python folder opens directory picker"
    assert_contains "$dir_py_out" "team_conda  [conda]" "Python directory picker lists Conda env"
    assert_contains "$dir_py_out" "team_venv  [venv]" "Python directory picker lists Python venv"
    if [ -f "${FIX_HOME}/.local/share/copyet/modules/team-env/1.0.copyet" ]; then
        pass "selecting Python env from entered directory created module"
    else
        fail "selecting Python env from entered directory did not write module"
    fi

    # Back navigation & value preservation in pyet create using bare `0` (and verifying "olala 0" does NOT trigger Back):
    # Global(2) -> Action(1 Python) -> 0 (Back) -> Action(4 Adopt container) -> path -> y -> (n) new cat -> 0 (Back to cat list) ->
    # pick 1 (core) -> name 'backnav/old' -> tags 'gpu' -> desc 'olala 0' -> default 'n' ->
    # at Review press '0' -> '0' (default) -> '0' (desc) -> '0' (tags) -> edit name to 'backnav/1.0' ->
    # Enter (keep tags 'gpu') -> Enter (keep desc 'olala 0') -> 'y' (default) -> '1' (Confirm!)
    local back_create_out=""
    back_create_out="$(HOME="$FIX_HOME" COPYET_GLOBAL_MODULES_DIR="$shared_glob_mods" PATH="${MOCK_BIN}:/usr/bin:/bin" \
        bash --noprofile --norc -c "
            source '$LMOD_MOCK'
            source '$REPO_ROOT/init/profile.sh'
            printf '2\n1\n0\n4\n%s\ny\nn\n0\n1\nbacknav/old\ngpu\nolala 0\nn\n0\n0\n0\n0\nbacknav/1.0\n\n\ny\n1\n' '${shared_sifs}/beta.sif' | pyet --no-color create
        " 2>&1)"
    assert_contains "$back_create_out" "(0) Back   (Ctrl-C) Cancel" "sub-menus display unified (0) Back   (Ctrl-C) Cancel footer"
    assert_contains "$back_create_out" "Module name [backnav/old]:" "going Back shows previously entered module name"
    assert_contains "$back_create_out" "Optional tags [gpu]:" "going Back preserves previously entered tags"
    assert_contains "$back_create_out" "Short description [olala 0]:" "input containing 0 ('olala 0') is preserved verbatim instead of triggering Back"
    if [ -f "${shared_glob_mods}/core/backnav/1.0.copyet" ]; then
        pass "create multi-step 0 Back re-edited module name while preserving prior tags/description"
        assert_contains "$(cat "${shared_glob_mods}/core/backnav/1.0.copyet")" "tags = gpu" "preserved tags written to re-edited module"
        assert_contains "$(cat "${shared_glob_mods}/core/backnav/1.0.copyet")" "olala 0" "preserved 'olala 0' description written verbatim to re-edited module"
    else
        fail "create Back navigation failed: $back_create_out"
    fi

    # Empty folder gives clear domain-specific error (Option A (4))
    local empty_dir="$TMP_ROOT/empty_sif_dir"
    mkdir -p "$empty_dir"
    local empty_out="" empty_rc=0
    set +e
    empty_out="$(HOME="$FIX_HOME" PATH="${MOCK_BIN}:/usr/bin:/bin" \
        bash --noprofile --norc -c "
            source '$REPO_ROOT/init/profile.sh'
            printf '4\n%s\n' '$empty_dir' | pyet --no-color create
        " 2>&1)"
    empty_rc=$?
    set -e
    assert_eq "$empty_rc" "1" "entering empty container directory returns 1 cleanly"
    assert_contains "$empty_out" "No Apptainer/Singularity images" "empty container folder reports clear message"
}

# --- Run All ---

test_provider_scanning
test_adoption_heuristics
test_create_cli
test_create_interactive_wizard

printf '  Result: %d passed, %d failed\n' "$TESTS_PASSED" "$TESTS_FAILED"
[ "$TESTS_FAILED" -eq 0 ]
