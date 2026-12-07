#!/usr/bin/env bats
# =============================================================================
# tests/unit/logger_test.bats — Smoke tests for lib/logger.sh
# =============================================================================
# Run: bats tests/unit/logger_test.bats
# Requires: bats-core
# =============================================================================

setup() {
    LIB_DIR="$BATS_TEST_DIRNAME/../../lib"
    # Override LOG_DIR base for tests
    export TEST_LOG_BASE
    TEST_LOG_BASE=$(mktemp -d)
}

teardown() {
    rm -rf "$TEST_LOG_BASE"
}

@test "logger: short_hash returns 8 hex chars" {
    # shellcheck source=/dev/null
    source "$LIB_DIR/logger.sh"
    result=$(short_hash "hello world")
    [ "${#result}" -eq 8 ]
    [[ "$result" =~ ^[0-9a-f]{8}$ ]]
}

@test "logger: short_hash is deterministic" {
    # shellcheck source=/dev/null
    source "$LIB_DIR/logger.sh"
    a=$(short_hash "test")
    b=$(short_hash "test")
    [ "$a" = "$b" ]
}

@test "logger: short_hash differs for different inputs" {
    # shellcheck source=/dev/null
    source "$LIB_DIR/logger.sh"
    a=$(short_hash "foo")
    b=$(short_hash "bar")
    [ "$a" != "$b" ]
}
