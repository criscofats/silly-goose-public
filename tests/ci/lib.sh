#!/bin/bash
# Shared helpers for the CI test scripts (sourced). Every check prints a
# PASS/FAIL line; finish() exits non-zero if any check failed.
# shellcheck disable=SC2034  # FAILS is read by finish()

FAILS=0

pass() { printf 'PASS  %s\n' "$*"; }

fail() {
    printf 'FAIL  %s\n' "$*"
    FAILS=$((FAILS + 1))
}

# strip ANSI colour codes from bootstrap.sh / ansible output
strip() { sed 's/\x1b\[[0-9;]*m//g'; }

# check_grep <description> <file> <ERE>: the pattern must appear in the file
check_grep() {
    if grep -qE -- "$3" "$2"; then
        pass "$1"
    else
        fail "$1"
        echo "      pattern not found: $3"
        echo "      last lines of $2:"
        tail -n 15 "$2" | sed 's/^/      | /'
    fi
}

# check_no_grep <description> <file> <ERE>: the pattern must NOT appear
check_no_grep() {
    if grep -qE -- "$3" "$2"; then
        fail "$1"
        grep -E -- "$3" "$2" | head -n 3 | sed 's/^/      | /'
    else
        pass "$1"
    fi
}

# check_cmd <description> <command...>: the command must succeed
check_cmd() {
    local desc="$1"
    shift
    if "$@" >/dev/null 2>&1; then pass "$desc"; else fail "$desc"; fi
}

# check_eq <description> <actual> <expected>
check_eq() {
    if [ "$2" = "$3" ]; then
        pass "$1"
    else
        fail "$1"
        echo "      expected: $3"
        echo "      actual:   $2"
    fi
}

finish() {
    echo
    if [ "$FAILS" -eq 0 ]; then
        echo "All checks passed."
    else
        echo "$FAILS check(s) failed."
        exit 1
    fi
}
