#!/usr/bin/env bats
# =============================================================================
# tests/unit/passwords_test.bats — Unit tests for lib/passwords.sh
# =============================================================================
# Tests focus on:
#   - Module loading
#   - Argument validation
#   - Detect logic via mocked csptest -pininfo (HAS / NO / UNKNOWN)
#   - Instruction generation in summary.txt
#   - Security: never logs password values
#   - Operates safely with or without passwords.json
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

    # Mock csptest binary — behavior depends on first arg
    export CSPTEST_BIN="${TMPROOT}/fake-csptest"
    # Skip sudo wrapper — call binary directly
    export PASSWORDS_AS_USER=""

    # Default mock: 2 containers, one without password, one with.
    # IMPORTANT: use printf, not echo. /bin/sh echo interprets backslash
    # escapes (e.g. \017 → 0x11), corrupting FQCNs.
    cat >"$CSPTEST_BIN" <<'EOF'
#!/bin/sh
if [ "$1" = "-keyset" ]; then
    printf '%s\n' 'CSP banner...'
    printf '%s\n' 'AcquireContext: OK'
    printf '%s\n' '\\.\HDIMAGE\11111111@2026-01-27-Petrov - Copy'
    printf '%s\n' '\\.\HDIMAGE\22222222@2025-07-10-Sidorov - Copy'
    printf '%s\n' 'OK.'
    exit 0
fi
if [ "$1" = "-passwd" ]; then
    for arg in "$@"; do
        case "$arg" in
            *Petrov*) printf '%s\n' 'No password needed'; exit 0 ;;
            *Sidorov*) printf '%s\n' 'Passwd needed. Passwd length min: 0, max: 160'; exit 0 ;;
        esac
    done
fi
exit 0
EOF
    chmod +x "$CSPTEST_BIN"

    source "${LIB_DIR}/logger.sh"
    source "${LIB_DIR}/secrets.sh"
    source "${LIB_DIR}/passwords.sh"
}

teardown() {
    rm -rf "$TMPROOT"
}

# -----------------------------------------------------------------------------
# Module loading and constants
# -----------------------------------------------------------------------------

@test "passwords.sh: loads after logger+secrets" {
    run bash -c "source ${LIB_DIR}/logger.sh; source ${LIB_DIR}/secrets.sh; source ${LIB_DIR}/passwords.sh; echo OK"
    [ "$status" -eq 0 ]
    [[ "$output" == *OK ]]
}

@test "passwords.sh: CSPTEST_BIN overridable" {
    [ "$CSPTEST_BIN" = "${TMPROOT}/fake-csptest" ]
}

# -----------------------------------------------------------------------------
# Argument validation
# -----------------------------------------------------------------------------

@test "passwords_run: empty srv_user → fatal" {
    run passwords_run "" ""
    [ "$status" -ne 0 ]
    grep -q "srv_user обязателен" "$LOG_ERR_FILE"
}

@test "passwords_run: missing csptest binary → fatal" {
    rm -f "$CSPTEST_BIN"
    run passwords_run "" "usr1cv8"
    [ "$status" -ne 0 ]
    grep -q "csptest не найден" "$LOG_ERR_FILE"
}

# -----------------------------------------------------------------------------
# Happy-path: detect 2 containers (one HAS, one NO), no json
# -----------------------------------------------------------------------------

@test "passwords_run: enumerates containers and reports state" {
    run passwords_run "" "usr1cv8"
    [ "$status" -eq 0 ]
    grep -q "Обнаружено контейнеров: 2" "$LOG_RUN_FILE"
    grep -q "1 без пароля, 1 с паролем" "$LOG_RUN_FILE"
}

@test "passwords_run: writes summary entry with counts" {
    passwords_run "" "usr1cv8"
    grep -q "Stage 7 (passwords)" "$LOG_SUMMARY"
    grep -q "DETECT: 1 без / 1 с" "$LOG_SUMMARY"
}

@test "passwords_run: writes per-container instruction blocks to summary" {
    passwords_run "" "usr1cv8"
    grep -q "Этап 7 — Установка паролей" "$LOG_SUMMARY"
    grep -q "Petrov" "$LOG_SUMMARY"
    grep -q "Sidorov" "$LOG_SUMMARY"
}

@test "passwords_run: includes critical warning about non-interactive csptest" {
    passwords_run "" "usr1cv8"
    grep -q "csptest -passwd НЕ работает" "$LOG_SUMMARY"
    grep -q "В ЖИВОМ ТЕРМИНАЛЕ" "$LOG_SUMMARY"
}

@test "passwords_run: emits NO_PASSWORD label for Petrov" {
    passwords_run "" "usr1cv8"
    # Find the section about Petrov and verify state
    awk '/Petrov/,/^---/' "$LOG_SUMMARY" | grep -q "БЕЗ ПАРОЛЯ"
}

@test "passwords_run: emits HAS_PASSWORD label for Sidorov" {
    passwords_run "" "usr1cv8"
    awk '/Sidorov/,/^---/' "$LOG_SUMMARY" | grep -q "ПАРОЛЬ УСТАНОВЛЕН"
}

# -----------------------------------------------------------------------------
# Empty / failure cases
# -----------------------------------------------------------------------------

@test "passwords_run: zero containers → SKIPPED, not fatal" {
    # Mock csptest to return empty enumeration
    cat >"$CSPTEST_BIN" <<'EOF'
#!/bin/sh
echo 'CSP banner'
echo 'OK.'
exit 0
EOF
    chmod +x "$CSPTEST_BIN"
    run passwords_run "" "usr1cv8"
    [ "$status" -eq 0 ]
    grep -q "Stage 7 (passwords).*SKIPPED" "$LOG_SUMMARY"
}

@test "passwords_run: csptest enum fails → SKIPPED, not fatal" {
    cat >"$CSPTEST_BIN" <<'EOF'
#!/bin/sh
echo 'error' >&2
exit 1
EOF
    chmod +x "$CSPTEST_BIN"
    run passwords_run "" "usr1cv8"
    [ "$status" -eq 0 ]
    grep -q "SKIPPED.*csptest" "$LOG_SUMMARY"
}

# -----------------------------------------------------------------------------
# JSON file handling
# -----------------------------------------------------------------------------

@test "passwords_run: with valid json — detects names without exposing values" {
    cat >"${TMPROOT}/passwords.json" <<EOF
{
  "version": 1,
  "containers": [
    {"name": "\\\\\\\\.\\\\HDIMAGE\\\\11111111@2026-01-27-Petrov - Copy", "password": "SECRET_VALUE_THAT_MUST_NEVER_LEAK"}
  ]
}
EOF
    chmod 600 "${TMPROOT}/passwords.json"

    passwords_run "${TMPROOT}/passwords.json" "usr1cv8"

    # Password value must NOT appear in any log
    ! grep -q "SECRET_VALUE_THAT_MUST_NEVER_LEAK" "$LOG_RUN_FILE"
    ! grep -q "SECRET_VALUE_THAT_MUST_NEVER_LEAK" "$LOG_ERR_FILE"
    ! grep -q "SECRET_VALUE_THAT_MUST_NEVER_LEAK" "$LOG_SUMMARY"
}

@test "passwords_run: invalid json → falls back to detect-only mode" {
    echo "not valid json {{{" >"${TMPROOT}/passwords.json"
    chmod 600 "${TMPROOT}/passwords.json"
    run passwords_run "${TMPROOT}/passwords.json" "usr1cv8"
    [ "$status" -eq 0 ]
    grep -q "не прошёл валидацию" "$LOG_RUN_FILE"
}

@test "passwords_run: non-existent json path → ignored (detect-only)" {
    run passwords_run "${TMPROOT}/nonexistent.json" "usr1cv8"
    [ "$status" -eq 0 ]
    grep -q "Stage 7 (passwords)" "$LOG_SUMMARY"
}

# -----------------------------------------------------------------------------
# Security: passwords never appear in any output
# -----------------------------------------------------------------------------

@test "passwords_run: instruction uses placeholders, not raw passwords" {
    cat >"${TMPROOT}/passwords.json" <<EOF
{
  "version": 1,
  "containers": [
    {"name": "\\\\\\\\.\\\\HDIMAGE\\\\11111111@2026-01-27-Petrov - Copy", "password": "leakable_password_123"}
  ]
}
EOF
    chmod 600 "${TMPROOT}/passwords.json"
    passwords_run "${TMPROOT}/passwords.json" "usr1cv8"

    grep -q "<NEW_PASSWORD" "$LOG_SUMMARY"
    ! grep -q "leakable_password_123" "$LOG_SUMMARY"
    ! grep -q "leakable_password_123" "$LOG_RUN_FILE"
}
