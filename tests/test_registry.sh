#!/usr/bin/env bash
# M2 tests: registry, COPYET_MODULEPATH, Lmod <name>/<version> resolution, list, info, use/unuse.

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

write_sample_module() {
    local path="$1"
    local mtype="$2"
    local tags="$3"
    local target="$4"
    local info_text="$5"
    local mgr="conda"
    local prov="lmod"
    local src="Anaconda3/2025.06-1"

    case "$mtype" in
        venv)
            mgr="venv"
            prov="system"
            src="/usr/bin/python3"
            ;;
        apptainer)
            mgr="apptainer"
            prov="system"
            src="/usr/bin/apptainer"
            ;;
    esac

    mkdir -p "$(dirname -- "$path")"
    cat > "$path" <<EOF
# copyet module file
[meta]
schema = 1
type = ${mtype}
tags = ${tags}

[runtime]
provider = ${prov}
source = ${src}
manager = ${mgr}
env_path = ${target}

[info]
${info_text}
EOF
}

# Build realistic multi-tier fixture tree
FIX_HOME="$TMP_ROOT/home"
USER_MODS="$FIX_HOME/.local/share/copyet/modules"
BYADMIN_MODS="$FIX_HOME/.local/share/copyet/modules-byadmin"
GLOBAL_PREFIX="$TMP_ROOT/global"
GLOBAL_CORE="$GLOBAL_PREFIX/modules/core"
GLOBAL_AIML="$GLOBAL_PREFIX/modules/ai-ml"
CUSTOM_TEAM="$TMP_ROOT/team_mods"

mkdir -p "$USER_MODS" "$BYADMIN_MODS" "$GLOBAL_CORE" "$GLOBAL_AIML" "$CUSTOM_TEAM"

printf 'AI / Machine Learning\n' > "$GLOBAL_AIML/header.txt"
printf 'Lab A Shared Modules\n' > "$CUSTOM_TEAM/header.txt"

# User modules: flat quicktest, versioned pytorch (with default -> 2.4-cuda12.4), non-numeric alpha
write_sample_module "$USER_MODS/quicktest.copyet" "venv" "cpu, dev" "/envs/quick" "Quick flat venv."
write_sample_module "$USER_MODS/pytorch/2.3-cuda12.1.copyet" "conda" "gpu, ml" "/envs/pt23" "User PT 2.3."
write_sample_module "$USER_MODS/pytorch/2.4-cuda12.4.copyet" "apptainer" "gpu, cuda12, ml" "/img/pt24.sif" "User PT 2.4 container."
write_sample_module "$USER_MODS/pytorch/dev.copyet" "venv" "dev" "/envs/ptdev" "User PT dev."
ln -s "2.4-cuda12.4.copyet" "$USER_MODS/pytorch/default"

# Numeric vs non-numeric resolution test (no default symlink: 2.10 must beat 2.4 and nightly)
write_sample_module "$USER_MODS/scipy/2.4.copyet" "conda" "cpu" "/envs/sp24" "SciPy 2.4"
write_sample_module "$USER_MODS/scipy/2.10.copyet" "conda" "cpu" "/envs/sp210" "SciPy 2.10"
write_sample_module "$USER_MODS/scipy/nightly.copyet" "conda" "cpu" "/envs/spnightly" "SciPy nightly"

# Non-numeric-only folder (no default symlink: should fall back to non-numeric)
write_sample_module "$USER_MODS/tools/alpha.copyet" "venv" "cpu" "/envs/talpha" "Tools alpha"
write_sample_module "$USER_MODS/tools/dev.copyet" "venv" "cpu" "/envs/tdev" "Tools dev"

# Global core & ai-ml (global ai-ml also has pytorch/2.4-cuda12.4 -> shadowed by user!)
write_sample_module "$GLOBAL_CORE/basepy/3.11.copyet" "venv" "cpu" "/global/basepy" "Global base python."
write_sample_module "$GLOBAL_AIML/pytorch/2.4-cuda12.4.copyet" "conda" "gpu, ml" "/global/pt24" "Global PT 2.4 conda."
write_sample_module "$GLOBAL_AIML/alphafold/2.3.2.copyet" "apptainer" "bio, gpu" "/global/af2.sif" "AlphaFold 2.3.2."

# Custom team root (added via pyet use)
write_sample_module "$CUSTOM_TEAM/labtool/1.0.copyet" "conda" "bio" "/team/labtool" "Team bio tool."

# --- 1. Default COPYET_MODULEPATH precedence & version resolution ---

test_resolution_and_precedence() {
    local out
    out="$(HOME="$FIX_HOME" COPYET_GLOBAL_PREFIX="$GLOBAL_PREFIX" \
        bash --noprofile --norc -c "
            source '$REPO_ROOT/init/profile.sh'
            source '$REPO_ROOT/lib/core/dispatch.sh'
            __copyet_load_core_libs
            __copyet_config_load
            __copyet_require_registry
            __copyet_registry_init_modulepath
            echo \"MP=\$COPYET_MODULEPATH\"

            __copyet_registry_resolve pytorch
            echo \"RES_PT=\$__COPYET_RES_ID|\$__COPYET_RES_TIER|\$__COPYET_RES_IS_DEFAULT|SHADOWS=\${#__COPYET_RES_SHADOW_IDS[@]}\"

            __copyet_registry_resolve pytorch/2.3-cuda12.1
            echo \"RES_EXACT=\$__COPYET_RES_ID|\$__COPYET_RES_IS_DEFAULT\"

            __copyet_registry_resolve quicktest
            echo \"RES_FLAT=\$__COPYET_RES_ID\"

            __copyet_registry_resolve scipy
            echo \"RES_NUM=\$__COPYET_RES_ID|\$__COPYET_RES_IS_DEFAULT\"

            __copyet_registry_resolve tools
            echo \"RES_NONNUM=\$__COPYET_RES_ID\"

            __copyet_registry_resolve alphafold
            echo \"RES_AF=\$__COPYET_RES_ID|\$__COPYET_RES_TIER\"
        ")"

    assert_contains "$out" "MP=${USER_MODS}:${BYADMIN_MODS}:${GLOBAL_CORE}:${GLOBAL_AIML}" "default COPYET_MODULEPATH puts user -> byadmin -> core -> ai-ml"
    assert_contains "$out" "RES_PT=pytorch/2.4-cuda12.4|USER DEFINED|1|SHADOWS=1" "unversioned pytorch resolves default symlink in user tier and records 1 shadow"
    assert_contains "$out" "RES_EXACT=pytorch/2.3-cuda12.1|0" "exact <name>/<ver> resolves non-default version"
    assert_contains "$out" "RES_FLAT=quicktest" "flat module resolves cleanly"
    assert_contains "$out" "RES_NUM=scipy/2.10|0" "highest numeric-leading version (2.10 > 2.4, ignoring nightly) wins"
    assert_contains "$out" "RES_NONNUM=tools/dev" "non-numeric fallback works when no numeric versions exist"
    assert_contains "$out" "RES_AF=alphafold/2.3.2|AI / Machine Learning" "global category header.txt sets tier title"
}

# --- 2. pyet list, --tag filtering, and shadow warnings ---

test_list_and_tag_filter() {
    local list_out list_err tag_out empty_out

    list_out="$(HOME="$FIX_HOME" COPYET_GLOBAL_PREFIX="$GLOBAL_PREFIX" \
        bash --noprofile --norc -c "source '$REPO_ROOT/init/profile.sh'; pyet --no-color list" 2>"$TMP_ROOT/list.err")"
    list_err="$(cat "$TMP_ROOT/list.err")"

    assert_contains "$list_out" "--- USER DEFINED ($USER_MODS)" "list shows USER DEFINED section"
    assert_contains "$list_out" "pytorch/2.4-cuda12.4 (D)" "list marks symlinked default with (D)"
    assert_contains "$list_out" "[apptainer]" "list shows runtime type badge"
    assert_contains "$list_out" "--- AI / Machine Learning ($GLOBAL_AIML)" "list uses header.txt title for category root"
    assert_contains "$list_out" "alphafold/2.3.2" "list displays global category module"
    assert_contains "$list_err" "Shadowed module 'pytorch/2.4-cuda12.4'" "list emits shadow collision warning to stderr"

    # Versioned modules sort newest-first within each software family (2.10 before 2.4 before nightly)
    local pt_order="" sc_order=""
    pt_order="$(printf '%s\n' "$list_out" | grep -oE 'pytorch/[^ ]+' | head -n 3 | tr '\n' ',')"
    sc_order="$(printf '%s\n' "$list_out" | grep -oE 'scipy/[^ ]+' | tr '\n' ',')"
    assert_eq "$pt_order" "pytorch/2.4-cuda12.4,pytorch/2.3-cuda12.1,pytorch/dev," "list sorts pytorch versions newest-first before non-numeric tags"
    assert_eq "$sc_order" "scipy/2.10,scipy/2.4,scipy/nightly," "list sorts scipy versions newest-first (2.10 before 2.4 before nightly)"

    # Case-insensitive --tag filter
    tag_out="$(HOME="$FIX_HOME" COPYET_GLOBAL_PREFIX="$GLOBAL_PREFIX" \
        bash --noprofile --norc -c "source '$REPO_ROOT/init/profile.sh'; pyet --no-color list --tag BIO" 2>/dev/null)"
    assert_contains "$tag_out" "alphafold/2.3.2" "list --tag BIO matches bio tag case-insensitively"
    assert_not_contains "$tag_out" "quicktest" "list --tag filters out non-matching modules"

    empty_out="$(HOME="$FIX_HOME" COPYET_GLOBAL_PREFIX="$GLOBAL_PREFIX" \
        bash --noprofile --norc -c "source '$REPO_ROOT/init/profile.sh'; pyet --no-color list --tag nonexistent" 2>/dev/null)"
    assert_contains "$empty_out" "No copyet modules matching tag 'nonexistent'" "list --tag reports empty matches cleanly"
}

# --- 3. pyet info across matching tiers (read-only) ---

test_info_command() {
    local info_out rc
    info_out="$(HOME="$FIX_HOME" COPYET_GLOBAL_PREFIX="$GLOBAL_PREFIX" \
        bash --noprofile --norc -c "source '$REPO_ROOT/init/profile.sh'; pyet --no-color info pytorch/2.4-cuda12.4")"

    assert_contains "$info_out" "copyet module: pytorch/2.4-cuda12.4 (D)" "info shows winning user module"
    assert_contains "$info_out" "User PT 2.4 container." "info prints [info] section"
    assert_contains "$info_out" "copyet module: pytorch/2.4-cuda12.4 (shadowed)" "info also prints shadowed lower-tier match"
    assert_contains "$info_out" "Global PT 2.4 conda." "info prints shadowed tier details"

    set +e
    HOME="$FIX_HOME" COPYET_GLOBAL_PREFIX="$GLOBAL_PREFIX" \
        bash --noprofile --norc -c "source '$REPO_ROOT/init/profile.sh'; pyet --no-color info doesnotexist" >/dev/null 2>&1
    rc=$?
    set -e
    assert_eq "$rc" "1" "info returns 1 for missing module"

    set +e
    HOME="$FIX_HOME" COPYET_GLOBAL_PREFIX="$GLOBAL_PREFIX" \
        bash --noprofile --norc -c "source '$REPO_ROOT/init/profile.sh'; pyet --no-color info ../bad" >/dev/null 2>&1
    rc=$?
    set -e
    assert_eq "$rc" "2" "info returns 2 for invalid identifier"
}

# --- 4. pyet use / unuse session mutation (and caller set -u safety) ---

test_use_unuse() {
    local use_out
    use_out="$(HOME="$FIX_HOME" COPYET_GLOBAL_PREFIX="$GLOBAL_PREFIX" \
        bash --noprofile --norc -c "
            set -u
            source '$REPO_ROOT/init/profile.sh'
            pyet --no-color use '$CUSTOM_TEAM'
            echo \"AFTER_PREPEND=\$COPYET_MODULEPATH\"
            pyet --no-color list --tag bio
            pyet --no-color unuse '$CUSTOM_TEAM'
            echo \"AFTER_UNUSE=\$COPYET_MODULEPATH\"
            pyet --no-color use --append '$CUSTOM_TEAM'
            echo \"AFTER_APPEND=\$COPYET_MODULEPATH\"
        ")"

    assert_contains "$use_out" "AFTER_PREPEND=${CUSTOM_TEAM}:${USER_MODS}:" "pyet use prepends custom root to COPYET_MODULEPATH"
    assert_contains "$use_out" "Lab A Shared Modules" "list displays newly used team root with header.txt"
    assert_contains "$use_out" "labtool/1.0" "list discovers modules inside used root"
    assert_contains "$use_out" "AFTER_UNUSE=${USER_MODS}:${BYADMIN_MODS}:${GLOBAL_CORE}:${GLOBAL_AIML}" "pyet unuse removes custom root cleanly"
    assert_contains "$use_out" "AFTER_APPEND=${USER_MODS}:${BYADMIN_MODS}:${GLOBAL_CORE}:${GLOBAL_AIML}:${CUSTOM_TEAM}" "pyet use --append adds root at end"

    local bad_rc=0
    set +e
    HOME="$FIX_HOME" bash --noprofile --norc -c "source '$REPO_ROOT/init/profile.sh'; pyet use '$TMP_ROOT/no_such_dir'" >/dev/null 2>&1
    bad_rc=$?
    set -e
    assert_eq "$bad_rc" "1" "pyet use fails cleanly on non-existent directory"
}

# --- 5. Collision & dangling default symlink warnings ---

test_collision_and_dangling_symlink() {
    local edge_root="$TMP_ROOT/edge_mods"
    mkdir -p "$edge_root/dup"
    write_sample_module "$edge_root/dup.copyet" "venv" "cpu" "/envs/dup_flat" "Flat dup"
    write_sample_module "$edge_root/dup/1.0.copyet" "venv" "cpu" "/envs/dup_v1" "Folder dup"
    ln -s "missing.copyet" "$edge_root/dup/default"

    local edge_out edge_err
    edge_out="$(COPYET_MODULEPATH="$edge_root" \
        bash --noprofile --norc -c "source '$REPO_ROOT/init/profile.sh'; pyet --no-color list" 2>"$TMP_ROOT/edge.err")"
    edge_err="$(cat "$TMP_ROOT/edge.err")"

    assert_contains "$edge_err" "Flat + folder collision" "warns on flat + versioned folder collision"
    assert_contains "$edge_err" "Dangling or invalid default symlink" "warns on dangling default symlink"
    assert_contains "$edge_out" "dup/1.0" "still lists valid versions when default symlink is dangling"
}

# --- 6. Dynamic global category discovery & COPYET_MODULEPATH sync ---

test_new_global_category_sync() {
    local dyn_global="$TMP_ROOT/dyn_global"
    local dyn_core="${dyn_global}/modules/core"
    local dyn_cat="${dyn_global}/modules/containers"
    mkdir -p "$dyn_core"
    write_sample_module "${dyn_core}/base/1.0.copyet" "venv" "cpu" "/envs/base" "Base"

    # Already-open shell initializes COPYET_MODULEPATH via `pyet list`, then a new
    # global category is added on disk (or via `pyet create`): subsequent `pyet list`
    # must immediately see it, while `pyet unuse` keeps it excluded.
    local sync_out
    sync_out="$(HOME="$FIX_HOME" COPYET_GLOBAL_PREFIX="$dyn_global" \
        bash --noprofile --norc -c "
            set -u
            source '$REPO_ROOT/init/profile.sh'
            pyet --no-color list >/dev/null
            echo \"BEFORE_MP=\$COPYET_MODULEPATH\"
            mkdir -p '$dyn_cat'
            cat > '${dyn_cat}/ngc.copyet' <<'MOD'
[meta]
schema = 1
type = apptainer
[runtime]
provider = system
source = /usr/bin/apptainer
manager = apptainer
env_path = /img/ngc.sif
MOD
            pyet --no-color list
            echo \"AFTER_MP=\$COPYET_MODULEPATH\"
            pyet --no-color unuse '$dyn_cat' >/dev/null
            echo '--- AFTER UNUSE ---'
            pyet --no-color list
        " 2>/dev/null)"

    assert_not_contains "$(printf '%s\n' "$sync_out" | grep '^BEFORE_MP=')" "$dyn_cat" "initial COPYET_MODULEPATH does not yet contain new global category"
    assert_contains "$sync_out" "AFTER_MP=" "captured updated COPYET_MODULEPATH"
    assert_contains "$(printf '%s\n' "$sync_out" | grep '^AFTER_MP=')" "$dyn_cat" "new global category automatically added to COPYET_MODULEPATH"
    assert_contains "$(printf '%s\n' "$sync_out" | sed '/--- AFTER UNUSE ---/,$d')" "ngc" "pyet list immediately shows module in newly created global category"
    assert_not_contains "$(printf '%s\n' "$sync_out" | sed -n '/--- AFTER UNUSE ---/,$p')" "ngc" "explicitly unused global category is not re-added by auto-sync"

    # Explicit user-supplied COPYET_MODULEPATH must never be mutated by global category auto-sync
    local custom_out
    custom_out="$(HOME="$FIX_HOME" COPYET_GLOBAL_PREFIX="$dyn_global" COPYET_MODULEPATH="$dyn_core" \
        bash --noprofile --norc -c "
            source '$REPO_ROOT/init/profile.sh'
            pyet --no-color list
            echo \"CUSTOM_MP=\$COPYET_MODULEPATH\"
        " 2>/dev/null)"
    assert_contains "$custom_out" "CUSTOM_MP=${dyn_core}" "explicit COPYET_MODULEPATH is preserved untouched"
    assert_not_contains "$custom_out" "ngc" "explicit COPYET_MODULEPATH does not auto-append unconfigured categories"

    # Explicit __copyet_registry_ensure_in_modulepath works even on an already-populated COPYET_MODULEPATH
    local ensure_out
    ensure_out="$(HOME="$FIX_HOME" COPYET_GLOBAL_PREFIX="$dyn_global" COPYET_MODULEPATH="$dyn_core" \
        bash --noprofile --norc -c "
            source '$REPO_ROOT/init/profile.sh'
            source '$REPO_ROOT/lib/core/dispatch.sh'
            __copyet_load_core_libs
            __copyet_config_load
            __copyet_require_registry
            __copyet_registry_ensure_in_modulepath '$dyn_cat'
            echo \"ENSURED_MP=\$COPYET_MODULEPATH\"
        ")"
    assert_contains "$ensure_out" "ENSURED_MP=${dyn_core}:${dyn_cat}" "__copyet_registry_ensure_in_modulepath appends newly created category cleanly"
}

# --- Run All ---

test_resolution_and_precedence
test_list_and_tag_filter
test_info_command
test_use_unuse
test_collision_and_dangling_symlink
test_new_global_category_sync

printf '  Result: %d passed, %d failed\n' "$TESTS_PASSED" "$TESTS_FAILED"
[ "$TESTS_FAILED" -eq 0 ]
