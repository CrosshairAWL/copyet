#!/usr/bin/env bash
# Zero-dependency Pure Bash test harness for copyet.
# Usage: ./tests/run_tests.sh [filter...]

set -euo pipefail

TESTS_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -- "$TESTS_DIR/.." && pwd)"
export COPYET_TEST_REPO_ROOT="$REPO_ROOT"

# --- Shared Assertion Library (sourced by test_*.sh) ---
# Test scripts run in isolated child processes so shell state never leaks across suites.

suites_run=0
suites_passed=0
suites_failed=0
failed_names=()

matches_filter() {
    local suite_name="$1"
    shift
    if [ "$#" -eq 0 ]; then
        return 0
    fi
    local f
    for f in "$@"; do
        case "$suite_name" in
            *"$f"*) return 0 ;;
        esac
    done
    return 1
}

main() {
    local filters=("$@")
    local test_file suite_name

    printf '=== copyet test suite ===\n'
    printf 'Repo: %s\n\n' "$REPO_ROOT"

    for test_file in "$TESTS_DIR"/test_*.sh; do
        [ -f "$test_file" ] || continue
        suite_name="$(basename -- "$test_file")"
        if [ "${#filters[@]}" -gt 0 ] && ! matches_filter "$suite_name" "${filters[@]}"; then
            continue
        fi

        suites_run=$((suites_run + 1))
        printf -- '--- Running %s ---\n' "$suite_name"
        if bash "$test_file"; then
            suites_passed=$((suites_passed + 1))
            printf '[PASS] %s\n\n' "$suite_name"
        else
            suites_failed=$((suites_failed + 1))
            failed_names+=("$suite_name")
            printf '[FAIL] %s\n\n' "$suite_name"
        fi
    done

    if [ "$suites_run" -eq 0 ]; then
        printf 'No matching test suites found.\n' >&2
        exit 1
    fi

    printf '=== Summary: %d/%d suites passed ===\n' "$suites_passed" "$suites_run"
    if [ "$suites_failed" -gt 0 ]; then
        printf 'Failed suites: %s\n' "${failed_names[*]}" >&2
        exit 1
    fi
}

main "$@"
