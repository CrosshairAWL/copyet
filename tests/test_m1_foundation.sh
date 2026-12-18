#!/usr/bin/env bash
# M1 Foundation & Installer test suite.

set -euo pipefail

REPO_ROOT="${COPYET_TEST_REPO_ROOT:-$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)}"
CUR_VER="$(tr -d '\r\n' < "$REPO_ROOT/VERSION")"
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
        *"$needle"*)
            pass "$msg"
            ;;
        *)
            fail "$msg (missing '$needle')"
            ;;
    esac
}

assert_not_contains() {
    local haystack="$1"
    local needle="$2"
    local msg="$3"
    case "$haystack" in
        *"$needle"*)
            fail "$msg (unexpected '$needle')"
            ;;
        *)
            pass "$msg"
            ;;
    esac
}

# --- 1. Static syntax & shellcheck checks ---

test_syntax_all_scripts() {
    local f failed=0
    while IFS= read -r f; do
        if ! bash -n "$f"; then
            failed=1
        fi
    done < <(find "$REPO_ROOT/bin" "$REPO_ROOT/init" "$REPO_ROOT/lib" "$REPO_ROOT/tests" -type f 2>/dev/null | sort)

    if [ "$failed" -eq 0 ]; then
        pass "bash -n passes on all scripts"
    else
        fail "bash -n reported syntax errors"
    fi
}

# --- 2. init/profile.sh silent startup, Bash guard, hygiene, and export -f ---

test_profile_init_and_export() {
    local out
    out="$(bash --noprofile --norc -c "source '$REPO_ROOT/init/profile.sh'" 2>&1)"
    assert_eq "$out" "" "init/profile.sh emits zero stdout and stderr"

    # Verify non-Bash POSIX sh guard if /bin/sh is not bash (or dash/sh)
    if command -v sh >/dev/null 2>&1; then
        local sh_out
        sh_out="$(sh -c "unset BASH_VERSION; . '$REPO_ROOT/init/profile.sh'" 2>&1)"
        assert_eq "$sh_out" "" "init/profile.sh guards non-Bash shells silently"
    fi

    # Verify exported functions, PATH idempotence, and helper cleanup
    local check_out
    check_out="$(bash --noprofile --norc -c "
        source '$REPO_ROOT/init/profile.sh'
        source '$REPO_ROOT/init/profile.sh'
        echo \"MODE=\$COPYET_INSTALL_MODE\"
        echo \"ROOT=\$COPYET_ROOT\"
        declare -F copyet >/dev/null && echo 'FN_COPYET=yes'
        declare -F pyet >/dev/null && echo 'FN_PYET=yes'
        declare -F __copyet_profile_init >/dev/null && echo 'LEAK_INIT=yes' || echo 'LEAK_INIT=no'
        # Count occurrences of repo bin in PATH
        IFS=':' read -ra parts <<< \"\$PATH\"
        cnt=0
        for p in \"\${parts[@]}\"; do
            [ \"\$p\" = '$REPO_ROOT/bin' ] && cnt=\$((cnt + 1))
        done
        echo \"BIN_COUNT=\$cnt\"
        # Child non-login shell inherits exported copyet/pyet without re-sourcing profile.sh
        bash --noprofile --norc -c 'pyet --version'
    ")"
    assert_contains "$check_out" "MODE=dev" "repo profile detects dev mode"
    assert_contains "$check_out" "ROOT=$REPO_ROOT" "repo profile sets COPYET_ROOT"
    assert_contains "$check_out" "FN_COPYET=yes" "copyet function defined"
    assert_contains "$check_out" "FN_PYET=yes" "pyet function defined"
    assert_contains "$check_out" "LEAK_INIT=no" "__copyet_profile_init cleaned up"
    assert_contains "$check_out" "BIN_COUNT=1" "PATH prepend is idempotent across re-source"
    assert_contains "$check_out" "copyet v${CUR_VER}" "exported pyet works in non-login child shell"
}

# --- 3. Dispatch, help, version, and unknown flags ---

test_cli_dispatch() {
    local ver_out help_out err_out rc
    ver_out="$(bash --noprofile --norc -c "source '$REPO_ROOT/init/profile.sh'; pyet -v")"
    assert_contains "$ver_out" "copyet v${CUR_VER}" "pyet -v prints VERSION"
    assert_contains "$ver_out" "Install mode" "pyet -v shows install mode"
    assert_contains "$ver_out" "$REPO_ROOT" "pyet -v shows active root"

    help_out="$(bash --noprofile --norc -c "source '$REPO_ROOT/init/profile.sh'; copyet --help")"
    assert_contains "$help_out" "Usage:" "copyet --help prints Usage"
    assert_contains "$help_out" "pyet-run" "copyet --help documents pyet-run"

    set +e
    err_out="$(bash --noprofile --norc -c "source '$REPO_ROOT/init/profile.sh'; pyet --bogus-flag" 2>&1)"
    rc=$?
    set -e
    assert_eq "$rc" "2" "unknown global flag returns exit code 2"
    assert_contains "$err_out" "Unknown option: --bogus-flag" "unknown global flag reports clean error"

    set +e
    err_out="$(bash --noprofile --norc -c "source '$REPO_ROOT/init/profile.sh'; source '$REPO_ROOT/lib/core/dispatch.sh'; __copyet_load_core_libs; __copyet_ui_init 0; __copyet_run_cmd_file nonexistent_cmd __copyet_cmd_none" 2>&1)"
    rc=$?
    set -e
    assert_eq "$rc" "1" "missing command handler returns exit code 1 cleanly"
    assert_contains "$err_out" "not available in this build" "missing command handler prints clean message"

    # Caller with set -u active must not crash on init or CLI commands
    local nounset_out
    nounset_out="$(bash --noprofile --norc -c "set -u; source '$REPO_ROOT/init/profile.sh'; pyet --no-color -v; pyet --help >/dev/null; echo SURVIVED")"
    assert_contains "$nounset_out" "SURVIVED" "init and CLI survive caller set -u"
}

# --- 4. Safe config precedence & injection resistance ---

test_config_precedence_and_safety() {
    local cfg_dir="$TMP_ROOT/cfg_test"
    local fake_home="$cfg_dir/home"
    local site_conf="$cfg_dir/site.conf"
    local user_conf="$cfg_dir/user.conf"
    local pwn_marker="$cfg_dir/pwned"
    mkdir -p "$fake_home"

    cat > "$site_conf" <<EOF
# Site config
COPYET_ADMIN_CONTACT="site-admin@example.org"
COPYET_LIMITER_ENABLE=1
COPYET_LIMITER_CORES=6
COPYET_DEFAULT_ENV_DIR="\$HOME/site-envs"
COPYET_GLOBAL_MODULES_DIR="\$COPYET_PREFIX/modules"
# Malicious injection attempts must never execute
COPYET_APPTAINER_TMPDIR="\$(touch $pwn_marker)/tmp"
UNSAFE_NON_COPYET_VAR="nope"
EOF

    cat > "$user_conf" <<EOF
COPYET_LIMITER_CORES=2 # inline comment
COPYET_ADMIN_CONTACT='literal-\$HOME'
EOF

    local cfg_out
    cfg_out="$(HOME="$fake_home" \
        COPYET_SITE_CONF="$site_conf" \
        COPYET_USER_CONF="$user_conf" \
        COPYET_COLOR="0" \
        bash --noprofile --norc -c "
            source '$REPO_ROOT/init/profile.sh'
            source '$REPO_ROOT/lib/core/config.sh'
            __copyet_config_load
            echo \"CONTACT=\$__COPYET_CFG_ADMIN_CONTACT\"
            echo \"LIM_EN=\$__COPYET_CFG_LIMITER_ENABLE\"
            echo \"LIM_CORES=\$__COPYET_CFG_LIMITER_CORES\"
            echo \"ENV_DIR=\$__COPYET_CFG_DEFAULT_ENV_DIR\"
            echo \"GLOBAL_MODS=\$__COPYET_CFG_GLOBAL_MODULES_DIR\"
            echo \"COLOR=\$__COPYET_CFG_COLOR\"
            echo \"TMPDIR=\$__COPYET_CFG_APPTAINER_TMPDIR\"
        ")"

    if [ ! -e "$pwn_marker" ]; then
        pass "config parser does not execute command substitution"
    else
        fail "SECURITY FAILURE: config parser executed command substitution!"
    fi

    assert_contains "$cfg_out" "CONTACT=literal-\$HOME" "single-quoted user config overrides site and stays literal"
    assert_contains "$cfg_out" "LIM_EN=1" "site config overrides built-in default"
    assert_contains "$cfg_out" "LIM_CORES=2" "user config overrides site config and strips inline comment"
    assert_contains "$cfg_out" "ENV_DIR=$fake_home/site-envs" "double-quoted \$HOME expands safely"
    assert_contains "$cfg_out" "GLOBAL_MODS=$REPO_ROOT/modules" "\$COPYET_PREFIX expands safely"
    assert_contains "$cfg_out" "COLOR=0" "explicit environment override wins over defaults/files"
}

# --- 5. copyet-setup --local full lifecycle ---

test_installer_local() {
    local loc_home="$TMP_ROOT/local_home"
    local loc_prefix="$loc_home/.local/share/copyet"
    local loc_rc="$loc_home/.bashrc"
    mkdir -p "$loc_home"
    printf '# pre-existing bashrc line\nexport FOO=bar\n' > "$loc_rc"

    HOME="$loc_home" "$REPO_ROOT/bin/copyet-setup" install --local --bashrc "$loc_rc" >/dev/null
    assert_eq "$(readlink "$loc_prefix/app/current")" "releases/v${CUR_VER}" "local install sets current symlink"
    if [ -d "$loc_prefix/modules" ]; then pass "local install creates modules dir"; else fail "missing local modules dir"; fi
    if [ -d "$loc_prefix/modules-byadmin" ]; then pass "local install creates modules-byadmin dir"; else fail "missing modules-byadmin dir"; fi

    # Idempotent re-install must not duplicate fenced block
    HOME="$loc_home" "$REPO_ROOT/bin/copyet-setup" install --local --bashrc "$loc_rc" >/dev/null
    local fence_count
    fence_count="$(grep -c '# >>> copyet init >>>' "$loc_rc")"
    assert_eq "$fence_count" "1" "local re-install keeps single fenced block in bashrc"

    # Source bashrc and verify installed pyet reports local mode
    local loc_ver
    loc_ver="$(HOME="$loc_home" bash --noprofile --norc -c "source '$loc_rc'; pyet --version")"
    assert_contains "$loc_ver" "Install mode  : local" "local install reports Install mode: local"
    assert_contains "$loc_ver" "copyet v${CUR_VER}" "local install reports VERSION"

    # Simulate a second release for stage / activate / rollback tests
    local mock_next="9.9.0-test"
    cp -R "$loc_prefix/app/releases/v${CUR_VER}" "$loc_prefix/app/releases/v${mock_next}"
    printf '%s\n' "$mock_next" > "$loc_prefix/app/releases/v${mock_next}/VERSION"

    # Stage current repo VERSION should NOT flip current when current points to v${mock_next}
    HOME="$loc_home" "$REPO_ROOT/bin/copyet-setup" activate --local "$mock_next" >/dev/null
    assert_eq "$(readlink "$loc_prefix/app/current")" "releases/v${mock_next}" "local activate switches current to v${mock_next}"

    HOME="$loc_home" "$REPO_ROOT/bin/copyet-setup" stage --local >/dev/null
    assert_eq "$(readlink "$loc_prefix/app/current")" "releases/v${mock_next}" "local stage does not alter current symlink"

    # Canary source of staged release
    local canary_ver
    canary_ver="$(HOME="$loc_home" bash --noprofile --norc -c "source '$loc_prefix/app/releases/v${CUR_VER}/init/profile.sh'; pyet -v")"
    assert_contains "$canary_ver" "copyet v${CUR_VER}" "staged local release runs cleanly for canary QA"

    # Rollback to v${CUR_VER}
    HOME="$loc_home" "$REPO_ROOT/bin/copyet-setup" rollback --local "v${CUR_VER}" >/dev/null
    assert_eq "$(readlink "$loc_prefix/app/current")" "releases/v${CUR_VER}" "local rollback flips current symlink"

    # Create user data to confirm non-purge uninstall preserves it
    printf 'user module\n' > "$loc_prefix/modules/sample.copyet"
    mkdir -p "$loc_home/.config/copyet"
    printf 'COPYET_COLOR=0\n' > "$loc_home/.config/copyet/copyet.conf"

    HOME="$loc_home" "$REPO_ROOT/bin/copyet-setup" uninstall --local --bashrc "$loc_rc" >/dev/null
    if [ ! -e "$loc_prefix/app" ]; then pass "local uninstall removes app/"; else fail "local uninstall left app/"; fi
    if [ -f "$loc_prefix/modules/sample.copyet" ]; then pass "local uninstall preserves modules/"; else fail "local uninstall wiped modules/"; fi
    if [ -f "$loc_home/.config/copyet/copyet.conf" ]; then pass "local uninstall preserves copyet.conf"; else fail "local uninstall wiped copyet.conf"; fi
    assert_not_contains "$(cat "$loc_rc")" "# >>> copyet init >>>" "local uninstall removes fenced bashrc block"
    assert_contains "$(cat "$loc_rc")" "export FOO=bar" "local uninstall preserves existing bashrc content"

    # Purge removes modules and config
    HOME="$loc_home" "$REPO_ROOT/bin/copyet-setup" uninstall --local --bashrc "$loc_rc" --purge >/dev/null
    if [ ! -e "$loc_prefix/modules" ]; then pass "local uninstall --purge removes modules/"; else fail "purge left modules/"; fi
    if [ ! -e "$loc_home/.config/copyet/copyet.conf" ]; then pass "local uninstall --purge removes copyet.conf"; else fail "purge left copyet.conf"; fi
}

# --- 6. copyet-setup --global & local-over-global coexistence ---

test_installer_global_and_override() {
    local shared_base="$TMP_ROOT/shared_sw"
    local glob_prefix="${shared_base}/copyet"
    local glob_profile="$TMP_ROOT/etc_profile_d/copyet.sh"
    local loc_home="$TMP_ROOT/coexist_home"
    local loc_rc="$loc_home/.bashrc"
    mkdir -p "$loc_home" "$shared_base"

    # Passing parent dir (--prefix .../shared_sw) auto-appends /copyet
    # Run under restrictive umask 077 to verify global dirs/files remain world-readable
    (umask 077 && "$REPO_ROOT/bin/copyet-setup" install --global --prefix "$shared_base" --profile-d "$glob_profile" >/dev/null)
    assert_eq "$(readlink "$glob_prefix/current")" "releases/v${CUR_VER}" "global install auto-appends /copyet and sets current symlink"
    if [ -f "$glob_prefix/etc/copyet.conf" ]; then pass "global install initializes etc/copyet.conf"; else fail "missing global copyet.conf"; fi
    if [ -f "$glob_prefix/etc/profile.d-copyet.sh" ]; then pass "global install saves profile.d template in etc/"; else fail "missing profile.d template"; fi
    if [ -d "$glob_prefix/modules/core" ]; then pass "global install creates modules/core"; else fail "missing modules/core"; fi
    if [ -f "$glob_profile" ]; then pass "global install writes profile.d shim"; else fail "missing profile.d shim"; fi

    # Verify world-readable/traversable permissions on global release and config (even under umask 077)
    local rel_mode="" prof_mode="" pyet_run_mode="" conf_mode="" shim_mode=""
    rel_mode="$(stat -c '%a' "$glob_prefix/releases/v${CUR_VER}")"
    prof_mode="$(stat -c '%a' "$glob_prefix/releases/v${CUR_VER}/init/profile.sh")"
    pyet_run_mode="$(stat -c '%a' "$glob_prefix/releases/v${CUR_VER}/bin/pyet-run")"
    conf_mode="$(stat -c '%a' "$glob_prefix/etc/copyet.conf")"
    shim_mode="$(stat -c '%a' "$glob_prefix/releases/v${CUR_VER}/share/container-shims/exit-shim.sh")"
    if [ $(( 8#${rel_mode} & 8#005 )) -eq 5 ]; then pass "global release dir is world-traversable (${rel_mode})"; else fail "global release dir not world-traversable (${rel_mode})"; fi
    if [ $(( 8#${prof_mode} & 8#004 )) -eq 4 ]; then pass "global profile.sh is world-readable (${prof_mode})"; else fail "global profile.sh not world-readable (${prof_mode})"; fi
    if [ $(( 8#${pyet_run_mode} & 8#005 )) -eq 5 ]; then pass "global pyet-run is world-executable (${pyet_run_mode})"; else fail "global pyet-run not world-executable (${pyet_run_mode})"; fi
    if [ $(( 8#${conf_mode} & 8#004 )) -eq 4 ]; then pass "global copyet.conf is world-readable (${conf_mode})"; else fail "global copyet.conf not world-readable (${conf_mode})"; fi
    if [ $(( 8#${shim_mode} & 8#005 )) -eq 5 ]; then pass "global exit-shim.sh is world-executable (${shim_mode})"; else fail "global exit-shim.sh not world-executable (${shim_mode})"; fi

    # Site config must NOT be overwritten on update (and passing .../copyet is idempotent, no /copyet/copyet)
    printf 'COPYET_ADMIN_CONTACT="custom@cluster.local"\n' > "$glob_prefix/etc/copyet.conf"
    "$REPO_ROOT/bin/copyet-setup" update --global --prefix "$glob_prefix" >/dev/null
    assert_contains "$(cat "$glob_prefix/etc/copyet.conf")" "custom@cluster.local" "global update preserves site copyet.conf"
    if [ ! -d "$glob_prefix/copyet" ]; then pass "global update with .../copyet does not double-append /copyet"; else fail "created nested copyet/copyet"; fi

    # --exact-prefix installs verbatim without appending /copyet
    local exact_dir="$TMP_ROOT/custom_exact_dir"
    "$REPO_ROOT/bin/copyet-setup" install --global --prefix "$exact_dir" --exact-prefix --profile-d none >/dev/null
    assert_eq "$(readlink "$exact_dir/current")" "releases/v${CUR_VER}" "--exact-prefix installs verbatim without /copyet suffix"

    # Non-root-first fallback when profile.d dir is not writable (simulates non-root admin + root_squash NFS)
    local ro_profd_dir="$TMP_ROOT/ro_profile_d"
    local ro_base="$TMP_ROOT/nonroot_nfs"
    mkdir -p "$ro_profd_dir" "$ro_base"
    chmod 555 "$ro_profd_dir"
    local nonroot_out="" nonroot_rc=0
    set +e
    nonroot_out="$("$REPO_ROOT/bin/copyet-setup" install --global --prefix "$ro_base" --profile-d "${ro_profd_dir}/copyet.sh" 2>&1)"
    nonroot_rc=$?
    set -e
    chmod 755 "$ro_profd_dir"
    assert_eq "$nonroot_rc" "0" "non-root global install succeeds when profile.d dir is unwritable"
    assert_contains "$nonroot_out" "sudo install -m 644 ${ro_base}/copyet/etc/profile.d-copyet.sh ${ro_profd_dir}/copyet.sh" "non-root global install prints exact sudo handoff command"
    if [ -f "${ro_base}/copyet/etc/profile.d-copyet.sh" ]; then pass "non-root global install saved staged profile.d template"; else fail "missing staged template"; fi

    # Interactive menu: global install (template-only), exit, and purge Danger Zone cancel
    local menu_base="$TMP_ROOT/menu_nfs"
    mkdir -p "$menu_base"
    local menu_inst_out=""
    menu_inst_out="$(HOME="$loc_home" COPYET_GLOBAL_PREFIX="" "$REPO_ROOT/bin/copyet-setup" menu <<EOF 2>&1
2
2
${menu_base}
1
2
EOF
)"
    assert_contains "$menu_inst_out" "| copyet-setup v${CUR_VER} ---" "interactive menu shows bordered splash card"
    assert_eq "$(readlink "${menu_base}/copyet/current")" "releases/v${CUR_VER}" "interactive menu global install deployed release"

    local menu_purge_out=""
    menu_purge_out="$(HOME="$loc_home" COPYET_GLOBAL_PREFIX="${menu_base}/copyet" "$REPO_ROOT/bin/copyet-setup" menu <<'EOF' 2>&1
2
1
5
2
y
EOF
)"
    assert_contains "$menu_purge_out" "DANGER: Irreversible Purge" "interactive purge shows Danger Zone card"
    assert_contains "$menu_purge_out" "Cancelled — nothing was removed." "typing 'y' instead of 'yes' cancels purge safely"
    if [ -d "${menu_base}/copyet/modules" ]; then pass "cancelled purge preserved global modules"; else fail "cancelled purge deleted modules"; fi

    local menu_exit_out="" menu_exit_rc=0
    set +e
    menu_exit_out="$(printf '0\n' | "$REPO_ROOT/bin/copyet-setup" menu 2>&1)"
    menu_exit_rc=$?
    set -e
    assert_eq "$menu_exit_rc" "0" "interactive menu (0) Exit returns 0 cleanly"
    assert_contains "$menu_exit_out" "Exited." "interactive menu (0) Exit prints Exited"

    # Invalid version activation fails cleanly
    set +e
    "$REPO_ROOT/bin/copyet-setup" activate --global --prefix "$glob_prefix" 9.9.9 >/dev/null 2>&1
    local bad_rc=$?
    set -e
    assert_eq "$bad_rc" "1" "activate rejects non-existent release"

    # Coexistence: global sourced first, then local overrides while retaining global visibility
    HOME="$loc_home" "$REPO_ROOT/bin/copyet-setup" install --local --bashrc "$loc_rc" >/dev/null
    local coexist_out
    coexist_out="$(HOME="$loc_home" bash --noprofile --norc -c "
        source '$glob_profile'
        source '$loc_rc'
        pyet --version
        source \"\$COPYET_ROOT/lib/core/config.sh\"
        __copyet_config_load
        echo \"GLOBAL_MODS=\$__COPYET_CFG_GLOBAL_MODULES_DIR\"
        echo \"SITE_CONTACT=\$__COPYET_CFG_ADMIN_CONTACT\"
    ")"
    assert_contains "$coexist_out" "Install mode  : local" "local install overrides global install mode"
    assert_contains "$coexist_out" "Global root   : $glob_prefix" "local install retains COPYET_GLOBAL_PREFIX"
    assert_contains "$coexist_out" "GLOBAL_MODS=$glob_prefix/modules" "local install retains global modules visibility"
    assert_contains "$coexist_out" "SITE_CONTACT=custom@cluster.local" "local install inherits site copyet.conf"

    # Global uninstall preserves etc/ and modules/ unless --purge
    "$REPO_ROOT/bin/copyet-setup" uninstall --global --prefix "$glob_prefix" --profile-d "$glob_profile" >/dev/null
    if [ ! -e "$glob_profile" ]; then pass "global uninstall removes profile.d shim"; else fail "profile.d shim remained"; fi
    if [ ! -e "$glob_prefix/releases" ]; then pass "global uninstall removes releases/"; else fail "releases/ remained"; fi
    if [ -f "$glob_prefix/etc/copyet.conf" ]; then pass "global uninstall preserves etc/copyet.conf"; else fail "etc/copyet.conf wiped"; fi
    if [ -d "$glob_prefix/modules/core" ]; then pass "global uninstall preserves modules/"; else fail "modules/ wiped"; fi

    # Populate envs/ with a dummy env to verify --purge preserves non-empty envs/
    mkdir -p "$glob_prefix/envs/demo_env"
    "$REPO_ROOT/bin/copyet-setup" uninstall --global --prefix "$glob_prefix" --profile-d "$glob_profile" --purge >/dev/null
    if [ ! -e "$glob_prefix/etc" ]; then pass "global uninstall --purge removes etc/"; else fail "purge left etc/"; fi
    if [ ! -e "$glob_prefix/modules" ]; then pass "global uninstall --purge removes modules/"; else fail "purge left modules/"; fi
    if [ -d "$glob_prefix/envs/demo_env" ]; then pass "global uninstall --purge preserves non-empty envs/"; else fail "purge wiped non-empty envs/"; fi
    if [ ! -e "$glob_prefix/images" ]; then pass "global uninstall --purge removes empty images/"; else fail "purge left empty images/"; fi

    # Empty envs/ and images/ are removed cleanly along with prefix on --purge
    "$REPO_ROOT/bin/copyet-setup" uninstall --global --prefix "$exact_dir" --exact-prefix --profile-d none --purge >/dev/null
    if [ ! -e "$exact_dir" ]; then pass "global uninstall --purge removes empty envs/, images/, and prefix"; else fail "purge left empty prefix dir: $exact_dir"; fi
}

test_ui_wrapping() {
    local ui_out="" warn_out="" err_out="" ok_out="" path_out="" raw_out=""
    local long_path="/shared/apps/very_long_directory_name/sub_directory/environments/pytorch_2.4_cuda12.4_prod"

    ui_out="$(bash --noprofile --norc -c "
        source '$REPO_ROOT/lib/core/ui.sh'
        __copyet_ui_init 0
        __copyet_ui_info 'Note: Python venv directories are kept in place (moving breaks hardcoded shebangs) — renaming copyet module name only.'
    ")"
    assert_contains "$ui_out" "| Note: Python venv directories are kept in place (moving breaks" "info wraps first line within 72 cols"
    assert_contains "$ui_out" $'\n| hardcoded shebangs) — renaming copyet module name only.' "info continues flush with '| '"

    warn_out="$(bash --noprofile --norc -c "
        source '$REPO_ROOT/lib/core/ui.sh'
        __copyet_ui_init 0
        __copyet_ui_warn 'Conda blocked creation because Anaconda default-channel Terms of Service are not accepted.'
    " 2>&1)"
    assert_contains "$warn_out" $'\n|        ' "warn aligns continuation line under message text"
    if printf '%s\n' "$warn_out" | awk 'length($0) > 72 { exit 1 }'; then
        pass "warn wrapped lines stay within 72 columns"
    else
        fail "warn wrapped line exceeded 72 columns: $warn_out"
    fi

    err_out="$(bash --noprofile --norc -c "
        source '$REPO_ROOT/lib/core/ui.sh'
        __copyet_ui_init 0
        __copyet_ui_err 'Collision: flat module foo.copyet already exists here. Choose another name or run rename.'
    " 2>&1)"
    assert_contains "$err_out" $'\n|       ' "err aligns continuation line under message text"
    if printf '%s\n' "$err_out" | awk 'length($0) > 72 { exit 1 }'; then
        pass "err wrapped lines stay within 72 columns"
    else
        fail "err wrapped line exceeded 72 columns: $err_out"
    fi

    ok_out="$(bash --noprofile --norc -c "
        source '$REPO_ROOT/lib/core/ui.sh'
        __copyet_ui_init 0
        __copyet_ui_ok 'Successfully completed environment verification and updated default symlink cleanly.'
    ")"
    assert_contains "$ok_out" $'\n|      ' "ok aligns continuation line under message text"

    path_out="$(bash --noprofile --norc -c "
        source '$REPO_ROOT/lib/core/ui.sh'
        __copyet_ui_init 0
        __copyet_ui_err 'Directory does not appear to be a valid Conda environment (missing conda-meta/): ${long_path}'
    " 2>&1)"
    assert_contains "$path_out" "$long_path" "long file path stays unbroken for copy-paste"
    assert_contains "$path_out" $'\n|       ' "long prose before path still wraps with aligned continuation"

    local label_path_out=""
    label_path_out="$(bash --noprofile --norc -c "
        source '$REPO_ROOT/lib/core/ui.sh'
        __copyet_ui_init 0
        __copyet_ui_ok 'Module created: ${long_path}'
    ")"
    if [ "$(printf '%s\n' "$label_path_out" | wc -l)" -eq 1 ]; then
        pass "compact 'Label: /path' status line stays on one line"
    else
        fail "compact 'Label: /path' was unexpectedly wrapped: $label_path_out"
    fi

    raw_out="$(bash --noprofile --norc -c "
        source '$REPO_ROOT/lib/core/ui.sh'
        __copyet_ui_init 0
        __copyet_ui_info '[DRY] pyet load some_long_module_name_that_should_not_be_wrapped_even_if_it_exceeds_72_columns'
    ")"
    if [ "$(printf '%s\n' "$raw_out" | wc -l)" -eq 1 ]; then
        pass "command replay lines remain unwrapped"
    else
        fail "command replay line was unexpectedly wrapped: $raw_out"
    fi

    local menu_col_out="" menu_plain_out=""
    menu_col_out="$(bash --noprofile --norc -c "
        source '$REPO_ROOT/lib/core/ui.sh'
        __copyet_ui_init 1
        __copyet_ui_info '(1) edit         Edit deps'
        __copyet_ui_info '(n) + Create new category'
        __copyet_ui_info '(0) Cancel'
        __copyet_ui_info '  [2] CUDA/12.4.0'
    ")"
    assert_contains "$menu_col_out" $'| \033[1m\033[36m(1)\033[0m edit' "numbered menu choice (1) uses bold cyan"
    assert_contains "$menu_col_out" $'| \033[1m\033[36m(n)\033[0m + Create new category' "single-letter menu choice (n) uses bold cyan"
    assert_contains "$menu_col_out" $'| \033[1m\033[36m(0)\033[0m Cancel' "numbered menu choice (0) uses bold cyan"
    assert_contains "$menu_col_out" $'|   \033[1m\033[36m[2]\033[0m CUDA/12.4.0' "indented item index [2] uses bold cyan"

    menu_plain_out="$(bash --noprofile --norc -c "
        source '$REPO_ROOT/lib/core/ui.sh'
        __copyet_ui_init 0
        __copyet_ui_info '(1) edit         Edit deps'
    ")"
    if [ "$menu_plain_out" = "| (1) edit         Edit deps" ]; then
        pass "numbered menu choice emits no ANSI codes when color disabled"
    else
        fail "unexpected plain menu output: $menu_plain_out"
    fi

    local badge_col_out="" badge_plain_out=""
    badge_col_out="$(bash --noprofile --norc -c "
        source '$REPO_ROOT/lib/core/ui.sh'
        __copyet_ui_init 1
        printf 'C=%s\n' \"\$(__copyet_ui_type_badge conda)\"
        printf 'V=%s\n' \"\$(__copyet_ui_type_badge venv)\"
        printf 'A=%s\n' \"\$(__copyet_ui_type_badge apptainer)\"
        printf 'L=%s\n' \"\$(__copyet_ui_style_trailing_badge 'lmod (Anaconda3/2025.06-1) [mamba]')\"
    ")"
    assert_contains "$badge_col_out" $'C=\033[32m[conda]\033[0m' "conda badge uses green"
    assert_contains "$badge_col_out" $'V=\033[36m[venv]\033[0m' "venv badge uses cyan"
    assert_contains "$badge_col_out" $'A=\033[35m[apptainer]\033[0m' "apptainer badge uses magenta"
    assert_contains "$badge_col_out" $'L=lmod (Anaconda3/2025.06-1) \033[32m[mamba]\033[0m' "trailing provider badge uses green for mamba"

    badge_plain_out="$(bash --noprofile --norc -c "
        source '$REPO_ROOT/lib/core/ui.sh'
        __copyet_ui_init 0
        __copyet_ui_style_trailing_badge 'system (/usr/bin/python3) [venv]'
    ")"
    assert_eq "$badge_plain_out" "system (/usr/bin/python3) [venv]" "trailing badge emits plain text when color disabled"

    # Alt-screen fallback (non-TTY / no-color must emit zero alt-screen escapes), breadcrumbs, and nav lines
    local nav_out=""
    nav_out="$(bash --noprofile --norc -c "
        source '$REPO_ROOT/lib/core/ui.sh'
        __copyet_ui_init 0
        __copyet_ui_alt_enter
        __copyet_ui_breadcrumb 'pyet create > Global > Module name'
        __copyet_ui_nav_line top
        __copyet_ui_nav_line sub
        __copyet_ui_alt_leave
    ")"
    assert_contains "$nav_out" "| Path: pyet create > Global > Module name" "breadcrumb helper formats path cleanly"
    assert_contains "$nav_out" "| (0) Exit" "top nav line formats (0) Exit"
    assert_contains "$nav_out" "| (0) Back   (Ctrl-C) Cancel" "sub nav line formats (0) Back   (Ctrl-C) Cancel"
    if [[ "$nav_out" != *$'\033[?1049h'* ]] && [[ "$nav_out" != *$'\033[?1049l'* ]]; then
        pass "alt-screen skips ANSI alt-buffer escapes on non-TTY / --no-color"
    else
        fail "alt-screen emitted escape sequences on non-TTY / --no-color"
    fi

    local nav_col_out=""
    nav_col_out="$(bash --noprofile --norc -c "
        source '$REPO_ROOT/lib/core/ui.sh'
        __copyet_ui_init 1
        __copyet_ui_nav_line sub
    ")"
    assert_contains "$nav_col_out" $'\033[1m\033[36m(0)\033[0m Back' "sub nav line highlights (0) in bold cyan"
    assert_contains "$nav_col_out" $'\033[1m\033[36m(Ctrl-C)\033[0m Cancel' "sub nav line highlights (Ctrl-C) in bold cyan"

    # Interrupt handling: __copyet_ui_read must return 130 immediately when interrupted
    # (never fall through with empty string), and __copyet_ui_confirm must return 1 (not default 'y')
    local int_out=""
    int_out="$(bash --noprofile --norc -c "
        source '$REPO_ROOT/lib/core/ui.sh'
        __copyet_ui_init 0
        __copyet_ui_alt_enter
        __copyet_ui_alt_on_signal
        val='untouched'
        rc=0
        __copyet_ui_read val 'Prompt: ' 0 <<<'ignored' || rc=\$?
        echo \"READ_RC=\$rc VAL=\$val\"
        crc=0
        __copyet_ui_confirm 'Proceed?' 'y' <<<'' || crc=\$?
        echo \"CONF_RC=\$crc\"
        __copyet_ui_alt_leave
        echo \"IN_READ=\${__COPYET_UI_IN_READ:-unset}\"
        echo \"TRAP=[\$(trap -p INT)]\"
    ")"
    assert_contains "$int_out" "READ_RC=130 VAL=untouched" "__copyet_ui_read returns 130 without modifying output var when interrupted"
    assert_contains "$int_out" "CONF_RC=1" "__copyet_ui_confirm returns 1 (never accepts default y) when interrupted"
    assert_contains "$int_out" "IN_READ=0" "__copyet_ui_alt_leave resets __COPYET_UI_IN_READ"
    assert_contains "$int_out" "TRAP=[]" "__copyet_ui_alt_leave restores caller INT trap cleanly"
}

test_hot_reload_on_update() {
    local hr_base="$TMP_ROOT/hotreload_sw"
    local hr_prefix="${hr_base}/copyet"
    local hr_profile="$TMP_ROOT/hotreload_profile_d/copyet.sh"
    local hr_home="$TMP_ROOT/hotreload_home"
    mkdir -p "$hr_base" "$hr_home"

    "$REPO_ROOT/bin/copyet-setup" install --global --prefix "$hr_base" --profile-d "$hr_profile" >/dev/null

    # Create a distinct v9.9.1 release with modified core (ui.sh) and provider (detect.sh) markers
    local v2_dir="${hr_prefix}/releases/v9.9.1"
    cp -R "${hr_prefix}/releases/v${CUR_VER}" "$v2_dir"
    printf '9.9.1\n' > "${v2_dir}/VERSION"
    cat >> "${v2_dir}/lib/core/ui.sh" <<'EOF'
__copyet_hotreload_ui_marker() { printf 'UI_V2_LOADED'; }
EOF
    cat >> "${v2_dir}/lib/providers/detect.sh" <<'EOF'
__copyet_hotreload_detect_marker() { printf 'DETECT_V2_LOADED'; }
EOF

    local hr_out=""
    hr_out="$(HOME="$hr_home" bash --noprofile --norc -c "
        set -u
        source '$hr_profile'
        pyet --no-color doctor >/dev/null
        echo \"BEFORE_VER=\$(pyet --no-color -v | head -n 1)\"
        echo \"BEFORE_KEY=\${__COPYET_ACTIVE_LOAD_KEY}\"
        declare -F __copyet_hotreload_ui_marker >/dev/null 2>&1 && echo 'BEFORE_UI=yes' || echo 'BEFORE_UI=no'

        # Flip current -> releases/v9.9.1 while this shell stays open (no re-source!)
        '$REPO_ROOT/bin/copyet-setup' activate --global --prefix '$hr_prefix' 9.9.1 >/dev/null
        pyet --no-color doctor >/dev/null
        echo \"AFTER_VER=\$(pyet --no-color -v | head -n 1)\"
        echo \"AFTER_KEY=\${__COPYET_ACTIVE_LOAD_KEY}\"
        declare -F __copyet_hotreload_ui_marker >/dev/null 2>&1 && echo \"UI=\$(__copyet_hotreload_ui_marker)\" || echo 'UI=missing'
        declare -F __copyet_hotreload_detect_marker >/dev/null 2>&1 && echo \"DET=\$(__copyet_hotreload_detect_marker)\" || echo 'DET=missing'

        # Roll back to v${CUR_VER} and then perform same-version in-place update (new inode)
        '$REPO_ROOT/bin/copyet-setup' rollback --global --prefix '$hr_prefix' '${CUR_VER}' >/dev/null
        pyet --no-color -v >/dev/null
        k_rb=\"\${__COPYET_ACTIVE_LOAD_KEY}\"
        '$REPO_ROOT/bin/copyet-setup' update --global --prefix '$hr_prefix' >/dev/null
        pyet --no-color -v >/dev/null
        k_up=\"\${__COPYET_ACTIVE_LOAD_KEY}\"
        [ \"\$k_rb\" != \"\$k_up\" ] && echo 'INPLACE_CHANGED=yes' || echo 'INPLACE_CHANGED=no'
    ")"

    assert_contains "$hr_out" "BEFORE_VER=| copyet v${CUR_VER}" "already-open shell starts on v${CUR_VER}"
    assert_contains "$hr_out" "BEFORE_UI=no" "v2 marker not present before activate"
    assert_contains "$hr_out" "AFTER_VER=| copyet v9.9.1" "already-open shell hot-reloads new VERSION without re-sourcing profile.sh"
    assert_contains "$hr_out" "UI=UI_V2_LOADED" "already-open shell hot-reloads cached lib/core/ui.sh"
    assert_contains "$hr_out" "DET=DETECT_V2_LOADED" "already-open shell hot-reloads cached lib/providers/detect.sh"
    assert_contains "$hr_out" "INPLACE_CHANGED=yes" "same-version in-place update invalidates release fingerprint via new directory inode"
}

# --- Run All ---

test_syntax_all_scripts
test_profile_init_and_export
test_cli_dispatch
test_config_precedence_and_safety
test_installer_local
test_installer_global_and_override
test_ui_wrapping
test_hot_reload_on_update

printf '  Result: %d passed, %d failed\n' "$TESTS_PASSED" "$TESTS_FAILED"
[ "$TESTS_FAILED" -eq 0 ]
