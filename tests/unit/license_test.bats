#!/usr/bin/env bats
# =============================================================================
# tests/unit/license_test.bats — Unit tests for lib/license.sh
# =============================================================================
# Strategy:
#   - Override CPCONFIG_BIN to a fake executable in TMPROOT (no root needed)
#   - Mock get_license_expire_days / get_license_type to return scenario values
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

    # Create fake cpconfig executable (just needs to be -x, contents don't matter
    # because we mock get_license_expire_days/get_license_type)
    FAKE_CPCONFIG="${TMPROOT}/cpconfig_fake"
    cat >"$FAKE_CPCONFIG" <<'EOF'
#!/bin/sh
echo "License validity:"
echo "FAKEX-FAKEX-FAKEX-FAKEX-FAKEX"
echo "Expires: 50 day(s)"
echo "License type: Demo."
EOF
    chmod +x "$FAKE_CPCONFIG"
    export CPCONFIG_BIN="$FAKE_CPCONFIG"

    # shellcheck source=/dev/null
    source "$LIB_DIR/logger.sh"
    # shellcheck source=/dev/null
    source "$LIB_DIR/detectors.sh"
    # shellcheck source=/dev/null
    source "$LIB_DIR/license.sh"
}

teardown() {
    rm -rf "$TMPROOT"
}

# Helper: mock detector functions
mock_license() {
    eval "get_license_expire_days() { printf '%s' '$1'; }"
    eval "get_license_type() { printf '%s' '$2'; }"
}

# -----------------------------------------------------------------------------
# Module structure
# -----------------------------------------------------------------------------

@test "license.sh: loads after deps" {
    [ "$_LICENSE_LOADED" = "1" ]
}

@test "thresholds: WARN=30, ERROR=7" {
    [ "$LICENSE_WARN_THRESHOLD" -eq 30 ]
    [ "$LICENSE_ERROR_THRESHOLD" -eq 7 ]
}

@test "CPCONFIG_BIN: overridable via env" {
    [ "$CPCONFIG_BIN" = "$FAKE_CPCONFIG" ]
    [ -x "$CPCONFIG_BIN" ]
}

# -----------------------------------------------------------------------------
# Threshold classification
# -----------------------------------------------------------------------------

@test "license_check: 94 days Demo → returns 0 (OK)" {
    mock_license 94 Demo
    run license_check
    [ "$status" -eq 0 ]
    grep -q "OK (94 дней" "$LOG_SUMMARY"
}

@test "license_check: 31 days → returns 0 (still OK, just above WARN)" {
    mock_license 31 Demo
    run license_check
    [ "$status" -eq 0 ]
}

@test "license_check: 25 days → returns 1 (warn)" {
    mock_license 25 Demo
    run license_check
    [ "$status" -eq 1 ]
    grep -q "WARN" "$LOG_SUMMARY"
}

@test "license_check: 7 days → returns 1 (warn boundary)" {
    mock_license 7 Demo
    run license_check
    [ "$status" -eq 1 ]
}

@test "license_check: 5 days → returns 2 (error)" {
    mock_license 5 Demo
    run license_check
    [ "$status" -eq 2 ]
    grep -q "ERROR" "$LOG_SUMMARY"
}

@test "license_check: 0 days → fatal" {
    mock_license 0 Expired
    run license_check
    [ "$status" -ne 0 ]
    grep -q "Лицензия истекла" "$LOG_ERR_FILE"
}

@test "license_check: dry-run → returns 0 even on expired license (informational only)" {
    LOG_DRY_RUN=1
    mock_license 0 Expired
    run license_check
    # In dry-run, expired license is reported as warning but doesn't fail
    [ "$status" -eq 0 ]
    grep -q "EXPIRED" "$LOG_SUMMARY"
}

@test "license_check: dry-run → still calls cpconfig (read-only is safe)" {
    LOG_DRY_RUN=1
    mock_license 50 Demo
    license_check
    # Real summary entries written, not the old "planned" placeholder
    grep -q "License days remaining" "$LOG_SUMMARY"
    grep -q "License type" "$LOG_SUMMARY"
}

@test "license_check: missing cpconfig → fatal" {
    rm -f "$FAKE_CPCONFIG"
    mock_license 50 Demo
    run license_check
    [ "$status" -ne 0 ]
    grep -q "cpconfig не найден" "$LOG_ERR_FILE"
}

# -----------------------------------------------------------------------------
# Security: serial number must NEVER appear in logs
# -----------------------------------------------------------------------------

@test "license_check: serial number pattern never appears in logs" {
    mock_license 50 Demo
    license_check || true
    # Serial pattern: 5 groups of 5 alphanumerics separated by dashes
    if grep -qE '[A-Z0-9]{5}-[A-Z0-9]{5}-[A-Z0-9]{5}-[A-Z0-9]{5}-[A-Z0-9]{5}' \
        "$LOG_RUN_FILE" "$LOG_SUMMARY" "$LOG_ERR_FILE"; then
        echo "FAIL: serial-like pattern found in logs"
        return 1
    fi
}
