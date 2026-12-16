#!/usr/bin/env bash
# M2 tests: lib/core/module_io.sh (identifiers, flag tokenizer, INI parser, validation, atomic writer).

set -euo pipefail

REPO_ROOT="${COPYET_TEST_REPO_ROOT:-$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)}"
TMP_ROOT="$(mktemp -d)"
trap 'rm -rf -- "$TMP_ROOT"' EXIT

# shellcheck source=/dev/null
source "$REPO_ROOT/lib/core/dispatch.sh"
# shellcheck source=/dev/null
source "$REPO_ROOT/lib/core/module_io.sh"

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

# --- 1. Identifier validation ---

test_identifier_validation() {
    if __copyet_mod_validate_id "pytorch" 1; then pass "accepts valid flat module name"; else fail "rejected pytorch"; fi
    if __copyet_mod_validate_id "pytorch/2.4-cuda12.4" 1; then pass "accepts valid <name>/<version>"; else fail "rejected pytorch/2.4-cuda12.4"; fi
    if __copyet_mod_validate_id "my_app+v1.0/rc-2_test" 1; then pass "accepts allowed chars [a-zA-Z0-9._+-]"; else fail "rejected valid chars"; fi

    if ! __copyet_mod_validate_id "../evil" 0; then pass "rejects path traversal .."; else fail "accepted .."; fi
    if ! __copyet_mod_validate_id "app/..1" 0; then pass "rejects embedded .."; else fail "accepted embedded .."; fi
    if ! __copyet_mod_validate_id "-flag" 0; then pass "rejects leading dash in name"; else fail "accepted leading dash"; fi
    if ! __copyet_mod_validate_id "app/-1.0" 0; then pass "rejects leading dash in version"; else fail "accepted dash version"; fi
    if ! __copyet_mod_validate_id "app/default" 0; then pass "rejects reserved version 'default'"; else fail "accepted default version"; fi
    if ! __copyet_mod_validate_id "a/b/c" 0; then pass "rejects nested slashes a/b/c"; else fail "accepted a/b/c"; fi
    if ! __copyet_mod_validate_id "bad name" 0; then pass "rejects spaces in module id"; else fail "accepted space"; fi

    # Reserved subcommand check: rejected when check_reserved=1, allowed for hand-crafted load when 0
    if ! __copyet_mod_validate_id "list" 1; then pass "rejects reserved CLI subcommand 'list' (check_reserved=1)"; else fail "accepted list"; fi
    if ! __copyet_mod_validate_id "load/1.0" 1; then pass "rejects reserved top-level 'load/1.0' (check_reserved=1)"; else fail "accepted load/1.0"; fi
    if __copyet_mod_validate_id "list" 0; then pass "allows hand-crafted 'list' when check_reserved=0"; else fail "blocked check_reserved=0"; fi
}

# --- 2. Quote-aware flag tokenizer ---

test_flag_tokenizer() {
    local pwn_marker="$TMP_ROOT/flag_pwned"

    __copyet_tokenize_flags '--bind /data:/data --nv'
    assert_eq "${#__COPYET_TOKENS[@]}" "3" "tokenizes plain flags into 3 tokens"
    assert_eq "${__COPYET_TOKENS[0]}" "--bind" "token 0 is --bind"
    assert_eq "${__COPYET_TOKENS[1]}" "/data:/data" "token 1 is /data:/data"
    assert_eq "${__COPYET_TOKENS[2]}" "--nv" "token 2 is --nv"

    __copyet_tokenize_flags "--bind \"/my data/dir:/mnt\" --env 'FOO=a b' --pwd /work"
    assert_eq "${#__COPYET_TOKENS[@]}" "6" "tokenizes quoted args with spaces cleanly"
    assert_eq "${__COPYET_TOKENS[1]}" "/my data/dir:/mnt" "double-quoted path preserves space"
    assert_eq "${__COPYET_TOKENS[3]}" "FOO=a b" "single-quoted value preserves space"

    __copyet_tokenize_flags "--env \"X=\$(touch $pwn_marker)\""
    if [ ! -e "$pwn_marker" ]; then pass "tokenizer never executes command substitution"; else fail "SECURITY: tokenizer executed \$()"; fi
    assert_eq "${__COPYET_TOKENS[1]}" "X=\$(touch $pwn_marker)" "command substitution text remains literal"

    if ! __copyet_tokenize_flags '--bind "/unterminated'; then
        pass "rejects unterminated double quote"
    else
        fail "accepted unterminated double quote"
    fi

    if ! __copyet_tokenize_flags "--bind '/unterminated"; then
        pass "rejects unterminated single quote"
    else
        fail "accepted unterminated single quote"
    fi
}

# --- 3. Full .copyet parsing, expansion, and injection safety ---

test_parse_full_module() {
    local fake_home="$TMP_ROOT/fake_home"
    local pwn_marker="$TMP_ROOT/parse_pwned"
    local mod_file="$TMP_ROOT/pt24.copyet"
    mkdir -p "$fake_home"

    # Deliberately place [env] before [runtime] and include CRLF to verify order/CRLF safety
    printf '# copyet module file\r\n' > "$mod_file"
    cat >> "$mod_file" <<EOF
[meta]
schema = 1 # schema version
type = conda # Phase 1 runtime
tags = gpu, cuda12, ml

[env]
HF_HOME = \$HOME/.cache/hf
ENV_BIN = \$COPYET_ENV_PATH/bin
LITERAL_CMD = \$(touch $pwn_marker)
KEEP_HASH = foo # not stripped in env

[runtime]
provider = lmod # loaded via Lmod
source = Anaconda3/2025.06-1
manager = conda
env_path = ~/envs/pt24

[deps]
lmod = CUDA/12.4.0 # GPU toolkit
lmod = cuDNN/9.1
path_prepend = \$HOME/custom/bin
path_append = /opt/extra/bin

[flags]
# Example container flags
--bind "/my data:/data"
--nv

[info]

PyTorch 2.4 GPU environment.
Notes: batch_size = 64 # keeps # and = verbatim

EOF

    HOME="$fake_home" __copyet_mod_read "$mod_file"
    HOME="$fake_home" __copyet_mod_validate

    if [ ! -e "$pwn_marker" ]; then pass "module parser never executes \$() payloads"; else fail "SECURITY: module parser executed \$()"; fi
    assert_eq "$__COPYET_MOD_SCHEMA" "1" "parsed schema=1"
    assert_eq "$__COPYET_MOD_TYPE" "conda" "parsed type=conda"
    assert_eq "$__COPYET_MOD_TAGS" "gpu, cuda12, ml" "parsed normalized tags"
    assert_eq "${#__COPYET_MOD_TAGS_ARR[@]}" "3" "parsed 3 tag items"
    assert_eq "$__COPYET_MOD_PROVIDER" "lmod" "parsed provider=lmod"
    assert_eq "$__COPYET_MOD_SOURCE" "Anaconda3/2025.06-1" "parsed source"
    assert_eq "$__COPYET_MOD_MANAGER" "conda" "parsed manager=conda"
    assert_eq "$__COPYET_MOD_ENV_PATH" "$fake_home/envs/pt24" "expanded ~/ in env_path"
    assert_eq "${#__COPYET_MOD_DEPS_LMOD[@]}" "2" "parsed repeatable lmod deps"
    assert_eq "${__COPYET_MOD_DEPS_LMOD[0]}" "CUDA/12.4.0" "lmod dep 0 stripped inline comment"
    assert_eq "${__COPYET_MOD_DEPS_LMOD[1]}" "cuDNN/9.1" "lmod dep 1"
    assert_eq "${__COPYET_MOD_DEPS_PATH_PREPEND[0]}" "$fake_home/custom/bin" "expanded \$HOME in path_prepend"
    assert_eq "${__COPYET_MOD_DEPS_PATH_APPEND[0]}" "/opt/extra/bin" "parsed path_append"
    assert_eq "${__COPYET_MOD_ENV_KEYS[0]}" "HF_HOME" "env key 0"
    assert_eq "${__COPYET_MOD_ENV_VALS[0]}" "$fake_home/.cache/hf" "expanded \$HOME in [env]"
    assert_eq "${__COPYET_MOD_ENV_VALS[1]}" "$fake_home/envs/pt24/bin" "expanded \$COPYET_ENV_PATH even when [env] preceded [runtime]"
    assert_eq "${__COPYET_MOD_ENV_VALS[2]}" "\$(touch $pwn_marker)" "[env] keeps \$(...) literal"
    assert_eq "${__COPYET_MOD_ENV_VALS[3]}" "foo # not stripped in env" "[env] preserves literal #"
    assert_eq "${#__COPYET_MOD_FLAGS_TOKENS[@]}" "3" "parsed 3 flag tokens across lines"
    assert_eq "${__COPYET_MOD_FLAGS_TOKENS[1]}" "/my data:/data" "flag token preserved quoted space"
    assert_contains "$__COPYET_MOD_INFO" "Notes: batch_size = 64 # keeps # and = verbatim" "[info] preserves = and # verbatim"

    # Fast meta-only peek
    __copyet_mod_read_meta "$mod_file"
    assert_eq "$__COPYET_META_TYPE" "conda" "fast meta read extracts type"
    assert_eq "${#__COPYET_META_TAGS_ARR[@]}" "3" "fast meta read extracts tags"
}

# --- 4. Schema validation errors ---

test_validation_errors() {
    __copyet_mod_reset
    __COPYET_MOD_SCHEMA="2"
    __COPYET_MOD_TYPE="conda"
    __COPYET_MOD_PROVIDER="lmod"
    __COPYET_MOD_SOURCE="Anaconda3/2025.06-1"
    __COPYET_MOD_MANAGER="conda"
    __COPYET_MOD_ENV_PATH="/tmp/e"
    if ! __copyet_mod_validate; then
        assert_contains "$__COPYET_MOD_ERROR" "schema" "rejects unsupported schema=2"
    else
        fail "accepted schema=2"
    fi

    __COPYET_MOD_SCHEMA="1"
    __COPYET_MOD_TYPE="docker"
    if ! __copyet_mod_validate; then
        assert_contains "$__COPYET_MOD_ERROR" "type" "rejects Phase 2 type=docker in Phase 1"
    else
        fail "accepted docker"
    fi

    __COPYET_MOD_TYPE="venv"
    __COPYET_MOD_MANAGER="conda"
    if ! __copyet_mod_validate; then
        assert_contains "$__COPYET_MOD_ERROR" "manager" "rejects manager=conda for type=venv"
    else
        fail "accepted wrong manager"
    fi

    __COPYET_MOD_MANAGER="venv"
    __COPYET_MOD_ENV_KEYS=("1BAD_KEY")
    if ! __copyet_mod_validate; then
        assert_contains "$__COPYET_MOD_ERROR" "1BAD_KEY" "rejects invalid env var key"
    else
        fail "accepted 1BAD_KEY"
    fi
}

# --- 5. Atomic writer round-trip ---

test_atomic_writer_roundtrip() {
    local out_file="$TMP_ROOT/written/pytorch/2.4.copyet"

    __copyet_mod_reset
    __COPYET_MOD_SCHEMA="1"
    __COPYET_MOD_TYPE="apptainer"
    __COPYET_MOD_TAGS="gpu, ml"
    __COPYET_MOD_PROVIDER="system"
    __COPYET_MOD_SOURCE="/usr/bin/apptainer"
    __COPYET_MOD_MANAGER="apptainer"
    __COPYET_MOD_ENV_PATH="/opt/images/pt24.sif"
    __COPYET_MOD_ENV_PATH_RAW="/opt/images/pt24.sif"
    __COPYET_MOD_DEPS_LMOD=("CUDA/12.4.0")
    __COPYET_MOD_ENV_KEYS=("TORCH_HOME")
    __COPYET_MOD_ENV_RAW_VALS=("\$HOME/.cache/torch")
    __COPYET_MOD_FLAGS_LINES=('--bind "/shared data:/data"' '--nv')
    __COPYET_MOD_INFO=$'Line one.\nLine two.'

    __copyet_mod_write "$out_file"
    if [ -f "$out_file" ]; then pass "atomic writer created target file and parent dirs"; else fail "missing written file"; fi

    local leftovers
    leftovers="$(find "$(dirname -- "$out_file")" -name '.copyet.tmp.*' | wc -l)"
    assert_eq "$leftovers" "0" "atomic writer leaves no temp files behind"

    # Re-read and verify round-trip fidelity
    local fake_home="$TMP_ROOT/rt_home"
    HOME="$fake_home" __copyet_mod_read "$out_file"
    __copyet_mod_validate
    assert_eq "$__COPYET_MOD_TYPE" "apptainer" "round-trip type preserved"
    assert_eq "$__COPYET_MOD_TAGS" "gpu, ml" "round-trip tags preserved"
    assert_eq "${__COPYET_MOD_DEPS_LMOD[0]}" "CUDA/12.4.0" "round-trip lmod dep preserved"
    assert_eq "${__COPYET_MOD_ENV_VALS[0]}" "$fake_home/.cache/torch" "round-trip env expanded cleanly"
    assert_eq "${__COPYET_MOD_FLAGS_TOKENS[1]}" "/shared data:/data" "round-trip quoted flag preserved"
    assert_eq "$__COPYET_MOD_INFO" $'Line one.\nLine two.' "round-trip multiline info preserved"
}

# --- Run All ---

test_identifier_validation
test_flag_tokenizer
test_parse_full_module
test_validation_errors
test_atomic_writer_roundtrip

printf '  Result: %d passed, %d failed\n' "$TESTS_PASSED" "$TESTS_FAILED"
[ "$TESTS_FAILED" -eq 0 ]
