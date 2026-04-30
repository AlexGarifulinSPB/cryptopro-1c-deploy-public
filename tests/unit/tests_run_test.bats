#!/usr/bin/env bats
# =============================================================================
# tests/unit/tests_run_test.bats — Unit tests for lib/tests.sh
# =============================================================================
# Tests focus on:
#   - Module structure and constants
#   - Argument validation
#   - Behavior with mocked CSPTEST_BIN/CERTMGR_BIN to control output
#   - Threshold detection (11 algos)
#   - Fail-counting / never-fatal contract
# =============================================================================

setup() {
    LIB_DIR="$BATS_TEST_DIRNAME/../../lib"

    TMPROOT=$(mktemp -d)
    export DEPLOY_ID="test_$$"
    export LOG_DRY_RUN=0
    export LOG_DIR="${TMPROOT}/log"
    export LOG_RUN_FILE="${LOG_DIR}/run.log"
    export LOG_ERR_FILE="${LOG_DIR}/err.log"
    export LOG_SUMMARY="${LOG_DIR}/summary.txt"
    mkdir -p "$LOG_DIR"
    : >"$LOG_RUN_FILE"; : >"$LOG_ERR_FILE"; : >"$LOG_SUMMARY"

    # Default fake binaries — return success with happy-path output
    export CSPTEST_BIN="${TMPROOT}/fake-csptest"
    export CERTMGR_BIN="${TMPROOT}/fake-certmgr"
    # Skip sudo wrapper — run binaries directly as test user
    export TESTS_AS_USER=""

    # csptest mock: depending on $1, return different stuff
    cat >"$CSPTEST_BIN" <<'EOF'
#!/bin/sh
case "$1" in
    -enum)
        # csptest -enum -info → "11 items found"
        echo "11 items found:"
        for i in $(seq 1 11); do echo "  Algorithm $i: GOST..."; done
        exit 0 ;;
    -keyset)
        # csptest -keyset -enum_containers -fqcn -verifycontext
        # The detector greps for "HDIMAGE" substring, so just include that.
        echo 'AcquireContext: OK'
        echo 'fake-fqcn-prefix-HDIMAGE-11111111-suffix'
        echo 'fake-fqcn-prefix-HDIMAGE-22222222-suffix'
        echo 'OK.'
        exit 0 ;;
    *)
        exit 0 ;;
esac
EOF
    chmod +x "$CSPTEST_BIN"

    # certmgr mock: return empty list by default (overridden per test)
    cat >"$CERTMGR_BIN" <<'EOF'
#!/bin/sh
exit 0
EOF
    chmod +x "$CERTMGR_BIN"

    # shellcheck source=/dev/null
    source "$LIB_DIR/logger.sh"
    # shellcheck source=/dev/null
    source "$LIB_DIR/detectors.sh"
    # shellcheck source=/dev/null
    source "$LIB_DIR/tests.sh"
}

teardown() {
    rm -rf "$TMPROOT"
}

# Helper: replace fake-csptest with a custom script
mock_csptest() {
    cat >"$CSPTEST_BIN"
    chmod +x "$CSPTEST_BIN"
}

# Helper: replace fake-certmgr with a custom script
mock_certmgr() {
    cat >"$CERTMGR_BIN"
    chmod +x "$CERTMGR_BIN"
}

# -----------------------------------------------------------------------------
# Module structure
# -----------------------------------------------------------------------------

@test "tests.sh: loads after deps" {
    [ "$_TESTS_LOADED" = "1" ]
}

@test "tests.sh: TESTS_EXPECTED_ALGOS = 11" {
    [ "$TESTS_EXPECTED_ALGOS" -eq 11 ]
}

@test "tests.sh: CSPTEST_BIN and CERTMGR_BIN overridable" {
    [ "$CSPTEST_BIN" = "${TMPROOT}/fake-csptest" ]
    [ "$CERTMGR_BIN" = "${TMPROOT}/fake-certmgr" ]
}

# -----------------------------------------------------------------------------
# Argument validation
# -----------------------------------------------------------------------------

@test "tests_run: empty srv_user → fatal" {
    run tests_run ""
    [ "$status" -ne 0 ]
}

# -----------------------------------------------------------------------------
# Happy path
# -----------------------------------------------------------------------------

@test "tests_run: all 3 checks pass with happy-path mocks" {
    run tests_run "usr1cv8"
    [ "$status" -eq 0 ]
    grep -q "Все финальные проверки пройдены" "$LOG_RUN_FILE"
    grep -qE "Stage 8 \(tests\)\s*:\s*OK" "$LOG_SUMMARY"
}

@test "tests_run: writes summary entries for each test" {
    tests_run "usr1cv8"
    grep -q "GOST algorithms" "$LOG_SUMMARY"
    grep -q "Containers visible" "$LOG_SUMMARY"
    grep -q "Certs in uMy store" "$LOG_SUMMARY"
}

@test "tests_run: GOST algorithms count is 11 in summary" {
    tests_run "usr1cv8"
    grep -qE "GOST algorithms\s*:\s*11" "$LOG_SUMMARY"
}

@test "tests_run: containers count is 2 in summary" {
    tests_run "usr1cv8"
    grep -qE "Containers visible\s*:\s*2" "$LOG_SUMMARY"
}

# -----------------------------------------------------------------------------
# Failure detection
# -----------------------------------------------------------------------------

@test "tests_run: wrong algo count → fail counted but not fatal" {
    # csptest returns "5 items found" instead of 11
    mock_csptest <<'EOF'
#!/bin/sh
case "$1" in
    -enum) echo "5 items found:"; exit 0 ;;
    -keyset)
        echo '\\.\HDIMAGE\one'
        exit 0 ;;
esac
EOF
    run tests_run "usr1cv8"
    [ "$status" -eq 0 ]    # still returns 0 — fails counted, not fatal
    grep -qE "Stage 8 \(tests\)\s*:\s*WARN" "$LOG_SUMMARY"
    grep -q "Ожидалось 11" "$LOG_RUN_FILE"
}

@test "tests_run: zero containers → fail counted but not fatal" {
    # csptest returns no HDIMAGE lines
    mock_csptest <<'EOF'
#!/bin/sh
case "$1" in
    -enum) echo "11 items found:"; exit 0 ;;
    -keyset) echo "AcquireContext: OK"; echo "OK."; exit 0 ;;
esac
EOF
    run tests_run "usr1cv8"
    [ "$status" -eq 0 ]
    grep -qE "Stage 8 \(tests\)\s*:\s*WARN" "$LOG_SUMMARY"
    grep -q "Контейнеров не обнаружено" "$LOG_RUN_FILE"
}

@test "tests_run: csptest binary missing → all tests fail but not fatal" {
    rm -f "$CSPTEST_BIN"
    run tests_run "usr1cv8"
    [ "$status" -eq 0 ]
    grep -qE "Stage 8 \(tests\)\s*:\s*WARN" "$LOG_SUMMARY"
}

# -----------------------------------------------------------------------------
# certmgr coverage
# -----------------------------------------------------------------------------

@test "tests_run: certmgr returns linked + unlinked counts" {
    mock_certmgr <<'EOF'
#!/bin/sh
cat <<EOM
Сертификат №1
  Ссылка на ключ : Есть
Сертификат №2
  Ссылка на ключ : Есть
Сертификат №3
  Ссылка на ключ : Нет
EOM
exit 0
EOF
    tests_run "usr1cv8"
    grep -qE "Certs in uMy store\s*:\s*3 \(2 linked, 1 unlinked\)" "$LOG_SUMMARY"
}

@test "tests_run: certmgr empty → 0 certs reported, not fatal" {
    mock_certmgr <<'EOF'
#!/bin/sh
exit 0
EOF
    run tests_run "usr1cv8"
    [ "$status" -eq 0 ]
    grep -qE "Certs in uMy store\s*:\s*0" "$LOG_SUMMARY"
}

# -----------------------------------------------------------------------------
# Critical contract: never fatal-exits
# -----------------------------------------------------------------------------

@test "tests_run: returns 0 even when all 3 checks fail (critical contract)" {
    # Both binaries missing — worst case
    rm -f "$CSPTEST_BIN" "$CERTMGR_BIN"
    run tests_run "usr1cv8"
    # MUST return 0 — otherwise Stage 9 (report_generate) would not run
    [ "$status" -eq 0 ]
    grep -qE "Stage 8 \(tests\)\s*:\s*WARN" "$LOG_SUMMARY"
}
