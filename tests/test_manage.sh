#!/usr/bin/env bash
# M6 tests: manage (rename, set-default, edit, delete + symlink & shared-target safety),
# doctor (system diagnostics, single module, --all audit), and init/completion.bash.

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
USER_MODS="$FIX_HOME/.local/share/copyet/modules"
ENVS_DIR="$TMP_ROOT/envs"
IMGS_DIR="$TMP_ROOT/imgs"
MOCK_BIN="$TMP_ROOT/mock_bin"
mkdir -p "$USER_MODS" "$ENVS_DIR" "$IMGS_DIR" "$MOCK_BIN"

# Mock conda binary supporting `conda rename -p <old> <new>`
cat > "$MOCK_BIN/conda" <<'EOF'
#!/usr/bin/env bash
if [ "${1:-}" = "rename" ] && [ "${2:-}" = "-p" ] && [ -n "${3:-}" ] && [ -n "${4:-}" ]; then
    mv -- "$3" "$4"
    exit 0
fi
exit 0
EOF
chmod +x "$MOCK_BIN/conda"

# Mock Lmod
LMOD_MOCK="$TMP_ROOT/lmod_mock.sh"
cat > "$LMOD_MOCK" <<'EOF'
module() {
    if [ "${1:-}" = "-t" ] && [ "${2:-}" = "avail" ]; then
        printf 'CUDA/12.4.0\nAnaconda3/2025.06-1\n' >&2
        return 0
    fi
    return 0
}
EOF

# Create realistic targets
VENV_1="$ENVS_DIR/myml"
mkdir -p "$VENV_1/bin"
printf '# activate\n' > "$VENV_1/bin/activate"

CONDA_1="$ENVS_DIR/pt24"
mkdir -p "$CONDA_1/conda-meta"

SIF_1="$IMGS_DIR/blast_2.15.sif"
printf '#!/usr/bin/env run-singularity\nSIF_MAGIC\n' > "$SIF_1"

# Create modules: flat myml, versioned pytorch/2.3 & pytorch/2.4 (default), apptainer bio/blast-2.15 + shared ref
cat > "$USER_MODS/myml.copyet" <<EOF
[meta]
schema = 1
type = venv
tags = ml, cpu

[runtime]
provider = system
source = /usr/bin/python3
manager = venv
env_path = ${VENV_1}

[info]
Flat ML venv.
EOF

mkdir -p "$USER_MODS/pytorch"
cat > "$USER_MODS/pytorch/2.3.copyet" <<EOF
[meta]
schema = 1
type = conda
tags = ml

[runtime]
provider = local
source = ${MOCK_BIN}/conda
manager = conda
env_path = ${CONDA_1}

[deps]
lmod = CUDA/12.4.0

[info]
PyTorch 2.3.
EOF

cat > "$USER_MODS/pytorch/2.4.copyet" <<EOF
[meta]
schema = 1
type = conda
tags = ml, gpu

[runtime]
provider = local
source = ${MOCK_BIN}/conda
manager = conda
env_path = ${CONDA_1}

[deps]
lmod = CUDA/12.4.0

[info]
PyTorch 2.4.
EOF
ln -s "2.4.copyet" "$USER_MODS/pytorch/default"

mkdir -p "$USER_MODS/bio"
cat > "$USER_MODS/bio/blast-2.15.copyet" <<EOF
[meta]
schema = 1
type = apptainer
tags = bio

[runtime]
provider = system
source = /usr/bin/env
manager = apptainer
env_path = ${SIF_1}
EOF

cat > "$USER_MODS/bio/blast-alias.copyet" <<EOF
[meta]
schema = 1
type = apptainer
tags = bio

[runtime]
provider = system
source = /usr/bin/env
manager = apptainer
env_path = ${SIF_1}
EOF

# --- 1. set-default & rename (promotion, default update, Venv refuse, Apptainer/Conda target rename) ---

test_manage_rename_and_default() {
    local out err

    # Promote flat myml -> myml/v1 with --rename-target (Venv MUST refuse moving dir!)
    out="$(HOME="$FIX_HOME" bash --noprofile --norc -c "
        source '$REPO_ROOT/init/profile.sh'
        pyet --no-color manage rename myml myml/v1 --rename-target
    " 2>"$TMP_ROOT/r_venv.err")"
    err="$(cat "$TMP_ROOT/r_venv.err")"
    if [ -f "$USER_MODS/myml/v1.copyet" ] && [ ! -e "$USER_MODS/myml.copyet" ]; then
        pass "flat module promoted to versioned myml/v1 cleanly"
    else
        fail "flat->versioned promotion failed"
    fi
    if [ -d "$VENV_1" ]; then
        pass "Venv target directory was NOT moved"
    else
        fail "Venv dir moved unexpectedly"
    fi
    assert_contains "$err" "Refusing to move Python venv directory" "warns clearly when refusing Venv target move"

    # Rename versioned default pytorch/2.4 -> pytorch/2.4-cu124 (default symlink must auto-update!)
    HOME="$FIX_HOME" bash --noprofile --norc -c "
        source '$REPO_ROOT/init/profile.sh'
        pyet --no-color manage rename pytorch/2.4 pytorch/2.4-cu124 >/dev/null
    "
    assert_eq "$(readlink "$USER_MODS/pytorch/default")" "2.4-cu124.copyet" "rename auto-updates default symlink to new version"

    # set-default switches default to pytorch/2.3
    HOME="$FIX_HOME" bash --noprofile --norc -c "
        source '$REPO_ROOT/init/profile.sh'
        pyet --no-color manage set-default pytorch/2.3 >/dev/null
    "
    assert_eq "$(readlink "$USER_MODS/pytorch/default")" "2.3.copyet" "set-default flips default symlink to 2.3.copyet"

    # Rename reserved subcommand rejected
    local rc=0
    set +e
    HOME="$FIX_HOME" bash --noprofile --norc -c "source '$REPO_ROOT/init/profile.sh'; pyet --no-color manage rename myml/v1 list" >/dev/null 2>&1
    rc=$?
    set -e
    assert_eq "$rc" "2" "rename rejects reserved CLI subcommand name 'list'"

    # Apptainer --rename-target moves .sif, updates env_path, AND warns about shared reference bio/blast-alias
    HOME="$FIX_HOME" bash --noprofile --norc -c "
        source '$REPO_ROOT/init/profile.sh'
        pyet --no-color manage rename bio/blast-2.15 bio/blast-2.15.0 --rename-target >/dev/null
    " 2>"$TMP_ROOT/r_sif.err"
    assert_contains "$(cat "$TMP_ROOT/r_sif.err")" "also reference" "warns about shared target before renaming .sif"
    if [ -f "$IMGS_DIR/bio_blast-2.15.0.sif" ] && [ ! -e "$SIF_1" ]; then
        pass "Apptainer --rename-target moved .sif file"
    else
        fail "Apptainer .sif move failed"
    fi
    assert_contains "$(cat "$USER_MODS/bio/blast-2.15.0.copyet")" "env_path = ${IMGS_DIR}/bio_blast-2.15.0.sif" "updated env_path in renamed Apptainer .copyet"

    # Conda --rename-target -y warns and invokes conda rename
    HOME="$FIX_HOME" bash --noprofile --norc -c "
        source '$REPO_ROOT/init/profile.sh'
        pyet --no-color manage rename pytorch/2.4-cu124 pytorch/2.4-final --rename-target -y >/dev/null
    " 2>"$TMP_ROOT/r_conda.err"
    assert_contains "$(cat "$TMP_ROOT/r_conda.err")" "2x disk" "Conda --rename-target prints explicit slow/2x disk warning"
    if [ -d "$ENVS_DIR/pytorch_2.4-final/conda-meta" ]; then
        pass "Conda --rename-target moved env via conda rename"
    else
        fail "Conda target rename failed"
    fi
    assert_contains "$(cat "$USER_MODS/pytorch/2.4-final.copyet")" "env_path = ${ENVS_DIR}/pytorch_2.4-final" "updated env_path in renamed Conda .copyet"

    # Interactive type-aware rename: Apptainer offers 3 options; choose (2) rename .sif file only
    local app_ren_out
    app_ren_out="$(HOME="$FIX_HOME" bash --noprofile --norc -c "
        source '$REPO_ROOT/init/profile.sh'
        printf '3\nbio/blast-2.15.0\n2\nblast_custom.sif\n' | pyet --no-color manage
    " 2>&1)"
    assert_contains "$app_ren_out" "Rename container .sif file only" "interactive rename shows .sif-only option for apptainer"
    if [ -f "$IMGS_DIR/blast_custom.sif" ] && [ -f "$USER_MODS/bio/blast-2.15.0.copyet" ]; then
        pass "interactive apptainer option (2) renamed .sif while keeping module name"
    else
        fail "interactive apptainer .sif-only rename failed"
    fi
    assert_contains "$(cat "$USER_MODS/bio/blast-2.15.0.copyet")" "env_path = ${IMGS_DIR}/blast_custom.sif" "interactive .sif-only rename updated env_path"

    # Interactive type-aware rename: Conda offers module-only rename with 2x-disk explanation
    local conda_ren_out
    conda_ren_out="$(HOME="$FIX_HOME" bash --noprofile --norc -c "
        source '$REPO_ROOT/init/profile.sh'
        printf '3\npytorch/2.4-final\npytorch/2.4-tmp\n' | pyet --no-color manage
    " 2>&1)"
    assert_contains "$conda_ren_out" "Conda env directories are kept in place" "interactive Conda rename explains module-only policy"
    if [[ "$conda_ren_out" != *"Rename BOTH"* ]] && [ -f "$USER_MODS/pytorch/2.4-tmp.copyet" ]; then
        pass "interactive Conda rename omits target-move menu and renames module only"
    else
        fail "interactive Conda rename failed"
    fi
    # Restore pytorch/2.4-final for downstream delete tests
    HOME="$FIX_HOME" bash --noprofile --norc -c "
        source '$REPO_ROOT/init/profile.sh'
        pyet --no-color manage rename pytorch/2.4-tmp pytorch/2.4-final >/dev/null
    "
}

# --- 2. edit (CLI flags + $EDITOR validation safety) ---

test_manage_edit() {
    # CLI field edits
    HOME="$FIX_HOME" bash --noprofile --norc -c "
        source '$REPO_ROOT/init/profile.sh'
        pyet --no-color manage edit myml/v1 \
            --tags 'ml, cpu, updated' \
            --info 'Updated description.' \
            --add-lmod 'CUDA/12.4.0' \
            --add-env 'FOO=bar' >/dev/null
    "
    local edited_txt
    edited_txt="$(cat "$USER_MODS/myml/v1.copyet")"
    assert_contains "$edited_txt" "tags = ml, cpu, updated" "edit --tags updates tags"
    assert_contains "$edited_txt" "Updated description." "edit --info updates [info]"
    assert_contains "$edited_txt" "lmod = CUDA/12.4.0" "edit --add-lmod adds Lmod dep"
    assert_contains "$edited_txt" "FOO = bar" "edit --add-env adds [env] entry"

    # --editor with bad schema must reject and preserve original file
    local bad_editor="$TMP_ROOT/bad_editor.sh"
    cat > "$bad_editor" <<'EOF'
#!/usr/bin/env bash
sed -i 's/schema = 1/schema = 99/' "$1"
EOF
    chmod +x "$bad_editor"

    local rc=0
    set +e
    HOME="$FIX_HOME" EDITOR="$bad_editor" bash --noprofile --norc -c "
        source '$REPO_ROOT/init/profile.sh'
        pyet --no-color manage edit myml/v1 --editor
    " >/dev/null 2>&1
    rc=$?
    set -e
    assert_eq "$rc" "1" "edit --editor rejects invalid post-edit schema"
    assert_contains "$(cat "$USER_MODS/myml/v1.copyet")" "schema = 1" "rejected edit --editor leaves live module intact"

    # Interactive menu-driven edit via top-level `pyet manage` picker:
    # Action 1 (edit) -> Enter (defaults to active myml/v1!) ->
    #   2 (Lmod) -> 1 (import newly loaded OpenMPI/5.0.3) -> 0 (back) ->
    #   3 (PATH) -> 1 (prepend) -> /opt/mytools/bin -> blank -> 0 (back) ->
    #   4 (Env)  -> 1 (add) -> NEW_K1=val1 -> NEW_K2=val2 -> blank -> 0 (back) ->
    #   1 (Save & exit)
    local menu_out
    menu_out="$(HOME="$FIX_HOME" \
        COPYET_ACTIVE_MODULE="myml/v1" \
        COPYET_ACTIVE_LMOD_LOADED="CUDA/12.4.0" \
        LOADEDMODULES="CUDA/12.4.0:OpenMPI/5.0.3" \
        bash --noprofile --norc -c "
            source '$LMOD_MOCK'
            source '$REPO_ROOT/init/profile.sh'
            printf '1\n\n2\n1\n0\n3\n1\n/opt/mytools/bin\n\n0\n4\n1\nNEW_K1=val1\nNEW_K2=val2\n\n0\n1\n' | pyet --no-color manage
        " 2>&1)"
    assert_contains "$menu_out" "| pyet manage ---" "manage displays bordered splash card"
    assert_contains "$menu_out" "| Path: pyet manage > User" "manage displays breadcrumb path"
    assert_contains "$menu_out" "(0) Exit" "manage top-level menu shows (0) Exit"
    assert_contains "$menu_out" "myml/v1" "manage picker lists user modules"

    local m_exit_out="" m_exit_rc=0
    set +e
    m_exit_out="$(HOME="$FIX_HOME" bash --noprofile --norc -c "
        source '$REPO_ROOT/init/profile.sh'
        printf '0\n' | pyet --no-color manage
    " 2>&1)"
    m_exit_rc=$?
    set -e
    assert_eq "$m_exit_rc" "0" "manage top-level (0) exit returns 0 cleanly"
    assert_contains "$m_exit_out" "Exited." "manage top-level (0) exit prints Exited"
    assert_contains "$menu_out" "(active)" "manage picker marks active module"
    assert_contains "$menu_out" "Detected newly loaded in this shell: OpenMPI/5.0.3" "interactive edit detects newly loaded shell Lmod modules"
    assert_contains "$menu_out" "run 'pyet load myml/v1' to reload" "interactive edit reminds to reload when editing active module"

    local menu_txt
    menu_txt="$(cat "$USER_MODS/myml/v1.copyet")"
    assert_contains "$menu_txt" "lmod = OpenMPI/5.0.3" "interactive edit imported newly loaded Lmod dep"
    assert_contains "$menu_txt" "path_prepend = /opt/mytools/bin" "interactive edit added path_prepend"
    assert_contains "$menu_txt" "NEW_K1 = val1" "interactive edit added first env var"
    assert_contains "$menu_txt" "NEW_K2 = val2" "interactive edit added second env var"

    # Interactive discard (0) leaves file unchanged
    HOME="$FIX_HOME" bash --noprofile --norc -c "
        source '$REPO_ROOT/init/profile.sh'
        printf '4\n1\nDISCARD_ME=nope\n\n0\n0\n' | pyet --no-color manage edit myml/v1 >/dev/null
    "
    if [[ "$(cat "$USER_MODS/myml/v1.copyet")" != *"DISCARD_ME"* ]]; then
        pass "interactive edit discard (0) leaves module unchanged"
    else
        fail "interactive edit discard wrote changes unexpectedly"
    fi
}

# --- 3. delete (module-only, --delete-target, shared warn, dangling default & empty dir cleanup) ---

test_manage_delete() {
    # Delete myml/v1 module-only -> keeps VENV_1 and removes empty myml/ folder
    HOME="$FIX_HOME" bash --noprofile --norc -c "
        source '$REPO_ROOT/init/profile.sh'
        pyet --no-color manage delete myml/v1 --module-only -y >/dev/null
    "
    if [ ! -e "$USER_MODS/myml" ]; then
        pass "delete removes empty <name>/ folder"
    else
        fail "left empty myml/ folder"
    fi
    if [ -d "$VENV_1" ]; then
        pass "delete --module-only preserves underlying venv"
    else
        fail "deleted venv unexpectedly"
    fi

    # Delete pytorch/2.3 (which is currently default!) -> dangling default symlink must be cleaned up
    HOME="$FIX_HOME" bash --noprofile --norc -c "
        source '$REPO_ROOT/init/profile.sh'
        pyet --no-color manage delete pytorch/2.3 --module-only -y >/dev/null
    "
    if [ ! -L "$USER_MODS/pytorch/default" ]; then
        pass "delete removes dangling default symlink"
    else
        fail "left dangling default symlink"
    fi

    # Seed ~/.conda/environments.txt to verify stale Conda registry cleanup
    mkdir -p "$FIX_HOME/.conda"
    printf '%s\n/keep/other_env\n' "$ENVS_DIR/pytorch_2.4-final" > "$FIX_HOME/.conda/environments.txt"

    # Interactive option (2) without typing 'yes' must cancel cleanly at Danger Zone
    local cancel_out
    cancel_out="$(HOME="$FIX_HOME" bash --noprofile --norc -c "
        source '$REPO_ROOT/init/profile.sh'
        printf '2\ny\n' | pyet --no-color manage delete pytorch/2.4-final
    " 2>&1)"
    assert_contains "$cancel_out" "Unregister from copyet only" "delete menu labels option 1 as unregister"
    assert_contains "$cancel_out" "DANGER: Irreversible Deletion" "delete option 2 shows Danger Zone card"
    assert_contains "$cancel_out" "Cancelled — nothing was deleted." "typing 'y' instead of 'yes' cancels permanent deletion"
    if [ -f "$USER_MODS/pytorch/2.4-final.copyet" ] && [ -d "$ENVS_DIR/pytorch_2.4-final" ]; then
        pass "cancelled Danger Zone preserves both module and target"
    else
        fail "cancelled Danger Zone deleted files unexpectedly"
    fi

    # Interactive option (2) + typing 'yes' permanently deletes module, target, and conda registry entry
    HOME="$FIX_HOME" bash --noprofile --norc -c "
        source '$REPO_ROOT/init/profile.sh'
        printf '2\nyes\n' | pyet --no-color manage delete pytorch/2.4-final >/dev/null
    "
    if [ ! -e "$USER_MODS/pytorch" ]; then
        pass "delete removes empty pytorch/ dir after last version removed"
    else
        fail "pytorch/ dir remained"
    fi
    if [ ! -e "$ENVS_DIR/pytorch_2.4-final" ]; then
        pass "delete confirmed with 'yes' removes underlying Conda env"
    else
        fail "Conda env remained"
    fi
    if ! grep -q "pytorch_2.4-final" "$FIX_HOME/.conda/environments.txt" && grep -q "/keep/other_env" "$FIX_HOME/.conda/environments.txt"; then
        pass "delete removes deleted Conda env from ~/.conda/environments.txt while preserving others"
    else
        fail "failed cleaning ~/.conda/environments.txt"
    fi
}

# --- 4. doctor (system report, single module, --all audit) ---

test_doctor() {
    local doc_mods="$TMP_ROOT/doc_mods"
    local good_venv="$TMP_ROOT/doc_good_venv"
    mkdir -p "$doc_mods/good" "$doc_mods/bad" "$good_venv/bin"
    printf '# activate\n' > "$good_venv/bin/activate"

    cat > "$doc_mods/good/1.0.copyet" <<EOF
[meta]
schema = 1
type = venv

[runtime]
provider = system
source = /usr/bin/env
manager = venv
env_path = ${good_venv}

[deps]
lmod = CUDA/12.4.0
EOF

    cat > "$doc_mods/bad/1.0.copyet" <<EOF
[meta]
schema = 1
type = conda

[runtime]
provider = lmod
source = MissingAnaconda/9.9
manager = conda
env_path = /nonexistent/conda/path

[deps]
lmod = MissingCUDA/99.0
EOF
    ln -s "gone.copyet" "$doc_mods/bad/default"

    # Bare doctor
    local sys_out
    sys_out="$(HOME="$FIX_HOME" COPYET_MODULEPATH="$doc_mods" \
        bash --noprofile --norc -c "source '$LMOD_MOCK'; source '$REPO_ROOT/init/profile.sh'; pyet --no-color doctor")"
    local cur_ver
    cur_ver="$(tr -d '\r\n' < "$REPO_ROOT/VERSION")"
    assert_contains "$sys_out" "| pyet doctor ---" "doctor prints bordered splash card"
    assert_contains "$sys_out" "System & Environment Diagnostics" "doctor prints diagnostics description"
    assert_contains "$sys_out" "Version       : ${cur_ver}" "doctor reports VERSION"
    assert_contains "$sys_out" "Detected Providers" "doctor reports detected providers"

    # Healthy single module -> exit 0
    if HOME="$FIX_HOME" COPYET_MODULEPATH="$doc_mods" \
        bash --noprofile --norc -c "source '$LMOD_MOCK'; source '$REPO_ROOT/init/profile.sh'; pyet --no-color doctor good/1.0 >/dev/null"; then
        pass "doctor good/1.0 returns 0 for valid module"
    else
        fail "doctor failed on healthy module"
    fi

    # Broken single module -> exit 1 with clear diagnostics
    local bad_out rc=0
    set +e
    bad_out="$(HOME="$FIX_HOME" COPYET_MODULEPATH="$doc_mods" \
        bash --noprofile --norc -c "source '$LMOD_MOCK'; source '$REPO_ROOT/init/profile.sh'; pyet --no-color doctor bad/1.0" 2>&1)"
    rc=$?
    set -e
    assert_eq "$rc" "1" "doctor bad/1.0 returns 1 on broken module"
    assert_contains "$bad_out" "env_path not found" "doctor flags missing env_path"
    assert_contains "$bad_out" "Lmod provider module not found" "doctor flags missing Lmod provider"
    assert_contains "$bad_out" "Lmod dependency not found" "doctor flags missing Lmod dep"

    # doctor --all flags dangling default symlink and returns 1
    local all_out
    set +e
    all_out="$(HOME="$FIX_HOME" COPYET_MODULEPATH="$doc_mods" \
        bash --noprofile --norc -c "source '$LMOD_MOCK'; source '$REPO_ROOT/init/profile.sh'; pyet --no-color doctor --all" 2>&1)"
    rc=$?
    set -e
    assert_eq "$rc" "1" "doctor --all returns 1 when broken modules exist"
    assert_contains "$all_out" "Dangling or invalid default symlink" "doctor --all flags dangling default symlink"
    assert_contains "$all_out" "2 module(s) checked" "doctor --all prints summary count"
}

# --- 5. Tab completion (init/completion.bash) ---

test_tab_completion() {
    local out
    out="$(HOME="$FIX_HOME" bash --noprofile --norc -c "
        set -u
        source '$REPO_ROOT/init/profile.sh'
        source '$REPO_ROOT/init/completion.bash'
        complete -p copyet
        complete -p pyet

        # Complete subcommand at position 1
        COMP_WORDS=(pyet cr)
        COMP_CWORD=1
        __copyet_complete
        echo \"POS1_CR=\${COMPREPLY[*]}\"

        COMP_WORDS=(pyet man)
        COMP_CWORD=1
        __copyet_complete
        echo \"POS1_MAN=\${COMPREPLY[*]}\"

        # Complete module names after 'load'
        COMP_WORDS=(pyet load b)
        COMP_CWORD=2
        __copyet_complete
        echo \"LOAD=\${COMPREPLY[*]}\"

        # Complete tags after 'list --tag'
        COMP_WORDS=(pyet list --tag b)
        COMP_CWORD=3
        __copyet_complete
        echo \"TAG=\${COMPREPLY[*]}\"

        # Complete manage sub-actions
        COMP_WORDS=(pyet manage s)
        COMP_CWORD=2
        __copyet_complete
        echo \"EM=\${COMPREPLY[*]}\"
    ")"

    assert_contains "$out" "complete -F __copyet_complete copyet" "completion registered for copyet"
    assert_contains "$out" "complete -F __copyet_complete pyet" "completion registered for pyet"
    assert_contains "$out" "POS1_CR=create" "completes 'create' subcommand under caller set -u"
    assert_contains "$out" "POS1_MAN=manage" "completes 'manage' subcommand under caller set -u"
    assert_contains "$out" "bio/blast-2.15.0" "completes versioned module IDs after 'pyet load'"
    assert_contains "$out" "TAG=bio" "completes module tags after 'pyet list --tag'"
    assert_contains "$out" "EM=set-default" "completes manage sub-actions"
}

test_manage_interactive_global() {
    local gmods="$TMP_ROOT/manage_glob_mods"
    mkdir -p "$gmods/core/app" "$gmods/ai-ml/pt"
    printf 'AI & Machine Learning\n' > "$gmods/ai-ml/header.txt"
    cat > "$gmods/ai-ml/pt/2.4.copyet" <<EOF
[meta]
schema = 1
type = venv
tags = ml

[runtime]
provider = system
source = /usr/bin/python3
manager = venv
env_path = ${VENV_1}
EOF

    # Bare `pyet manage` with writable global dir shows Scope -> Global -> category -> set-default
    local gm_out=""
    gm_out="$(HOME="$FIX_HOME" COPYET_GLOBAL_MODULES_DIR="$gmods" bash --noprofile --norc -c "
        source '$REPO_ROOT/init/profile.sh'
        printf '2\n2\n2\n1\n' | pyet --no-color manage
    " 2>&1)"
    assert_contains "$gm_out" "Select module scope:" "manage shows scope picker when global dir is writable"
    assert_contains "$gm_out" "ai-ml — AI & Machine Learning" "manage global category picker displays header.txt title"
    assert_contains "$gm_out" "Global modules (${gmods}/ai-ml):" "manage global picker uses Global modules heading"
    assert_eq "$(readlink "$gmods/ai-ml/pt/default")" "2.4.copyet" "interactive global manage set-default created symlink"

    # Shortcut `pyet manage --global ai-ml` skips scope & category prompts
    local gm_short=""
    gm_short="$(HOME="$FIX_HOME" COPYET_GLOBAL_MODULES_DIR="$gmods" bash --noprofile --norc -c "
        source '$REPO_ROOT/init/profile.sh'
        printf '0\n' | pyet --no-color manage --global ai-ml
    " 2>&1)"
    if [[ "$gm_short" != *"Select module scope:"* ]] && [[ "$gm_short" != *"Select global section/category"* ]]; then
        pass "pyet manage --global <cat> skips scope and category prompts"
    else
        fail "pyet manage --global <cat> unexpectedly showed scope/category prompt"
    fi
    assert_contains "$gm_short" "Scope: Global (ai-ml)" "pyet manage --global <cat> displays global scope banner"

    # Fixed `(m)` Manage categories: rename category (with space re-prompt), edit title, delete empty & refuse non-empty
    mkdir -p "$gmods/emptycat"
    local gm_ren=""
    gm_ren="$(HOME="$FIX_HOME" COPYET_GLOBAL_MODULES_DIR="$gmods" bash --noprofile --norc -c "
        source '$REPO_ROOT/init/profile.sh'
        printf 'm\n1\n3\nbad name\nrenamedcat\n' | pyet --no-color manage --global
    " 2>&1)"
    assert_contains "$gm_ren" "(m) Manage categories" "manage global category picker offers fixed (m) key"
    assert_contains "$gm_ren" "no spaces allowed" "category rename explains space rule and re-prompts"
    if [ -d "$gmods/renamedcat" ] && [ ! -e "$gmods/emptycat" ]; then
        pass "manage categories renamed emptycat -> renamedcat"
    else
        fail "manage categories rename failed: $gm_ren"
    fi

    local gm_title=""
    gm_title="$(HOME="$FIX_HOME" COPYET_GLOBAL_MODULES_DIR="$gmods" bash --noprofile --norc -c "
        source '$REPO_ROOT/init/profile.sh'
        printf 'm\n2\n2\nDeep Learning & AI\n' | pyet --no-color manage --global
    " 2>&1)"
    assert_contains "$gm_title" "Updated title for 'ai-ml'" "manage categories prints title update confirmation"
    assert_eq "$(cat "$gmods/ai-ml/header.txt")" "Deep Learning & AI" "manage categories updated header.txt title"

    local gm_nonempty="" gm_ne_rc=0
    set +e
    gm_nonempty="$(HOME="$FIX_HOME" COPYET_GLOBAL_MODULES_DIR="$gmods" bash --noprofile --norc -c "
        source '$REPO_ROOT/init/profile.sh'
        printf 'm\n3\n2\n' | pyet --no-color manage --global
    " 2>&1)"
    gm_ne_rc=$?
    set -e
    assert_eq "$gm_ne_rc" "1" "manage categories refuses deleting non-empty category"
    assert_contains "$gm_nonempty" "still contains" "non-empty category delete prints clear warning"

    local gm_del=""
    gm_del="$(HOME="$FIX_HOME" COPYET_GLOBAL_MODULES_DIR="$gmods" bash --noprofile --norc -c "
        source '$REPO_ROOT/init/profile.sh'
        printf 'm\n3\n3\ny\n' | pyet --no-color manage --global
    " 2>&1)"
    if [ ! -e "$gmods/renamedcat" ]; then
        pass "manage categories deleted empty category cleanly"
    else
        fail "manage categories failed deleting empty category: $gm_del"
    fi

    # Back navigation in manage using `0`: Scope(2) -> (m) -> (1) Rename -> 0 -> (2) Edit title -> 0 -> 0 (to cat picker) -> (2) ai-ml -> (2) set-default -> 0 (to action menu) -> 0 (to cat picker) -> 0 (to scope) -> (0) Exit
    local gm_back="" gm_back_rc=0
    set +e
    gm_back="$(HOME="$FIX_HOME" COPYET_GLOBAL_MODULES_DIR="$gmods" bash --noprofile --norc -c "
        source '$REPO_ROOT/init/profile.sh'
        printf '2\nm\n1\n0\n2\n0\n0\n2\n2\n0\n0\n0\n0\n' | pyet --no-color manage
    " 2>&1)"
    gm_back_rc=$?
    set -e
    assert_eq "$gm_back_rc" "0" "multi-level 0 Back navigation across manage and Manage categories exits 0 cleanly"
    assert_contains "$gm_back" "(0) Back   (Ctrl-C) Cancel" "manage sub-menus display unified (0) Back   (Ctrl-C) Cancel footer"
    assert_contains "$gm_back" "| Path: pyet manage > Global > Manage categories" "manage displays nested category management breadcrumb"
    assert_contains "$gm_back" "Exited." "backing all the way up to Scope and pressing 0 prints Exited"

    # Back out of Rename -> immediately pick Edit title and save
    local gm_back_edit=""
    gm_back_edit="$(HOME="$FIX_HOME" COPYET_GLOBAL_MODULES_DIR="$gmods" bash --noprofile --norc -c "
        source '$REPO_ROOT/init/profile.sh'
        printf 'm\n1\n0\n2\n2\nAI Back-Nav Title\n' | pyet --no-color manage --global
    " 2>&1)"
    assert_contains "$gm_back_edit" "Updated title for 'ai-ml'" "backing out of Rename with 0 allows immediate Edit title"
    assert_eq "$(cat "$gmods/ai-ml/header.txt")" "AI Back-Nav Title" "backing out of Rename returns to Manage Global Categories for Edit title"

    # Read-only global dir hides scope prompt in bare `pyet manage`
    chmod 555 "$gmods/core" "$gmods/ai-ml" "$gmods"
    local gm_ro=""
    gm_ro="$(HOME="$FIX_HOME" COPYET_GLOBAL_MODULES_DIR="$gmods" bash --noprofile --norc -c "
        source '$REPO_ROOT/init/profile.sh'
        printf '0\n' | pyet --no-color manage
    " 2>&1)"
    chmod 755 "$gmods" "$gmods/core" "$gmods/ai-ml"
    if [[ "$gm_ro" != *"Select module scope:"* ]]; then
        pass "read-only global dir hides scope prompt in pyet manage"
    else
        fail "pyet manage unexpectedly showed scope prompt for read-only global dir"
    fi
}

# --- Run All ---

test_manage_rename_and_default
test_manage_edit
test_manage_delete
test_doctor
test_tab_completion
test_manage_interactive_global

printf '  Result: %d passed, %d failed\n' "$TESTS_PASSED" "$TESTS_FAILED"
[ "$TESTS_FAILED" -eq 0 ]
