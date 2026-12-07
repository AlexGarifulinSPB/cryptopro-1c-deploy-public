#!/usr/bin/env bats
# =============================================================================
# tests/unit/prereq_test.bats — Unit tests for lib/prereq.sh
# =============================================================================
# Note: Real apt install / update-ca-certificates aren't tested here — those
# require root and would modify the system. We test:
#   - PREREQ_APT_PKGS contains expected packages
#   - prereq_run respects LOG_DRY_RUN (no real apt calls)
#   - Dependency loading works
#
# Real installation flow is verified via integration test on <your-host> (manual).
# =============================================================================

setup() {
    LIB_DIR="$BATS_TEST_DIRNAME/../../lib"

    TMPROOT=$(mktemp -d)
    export DEPLOY_ID="test_$$"
    export LOG_DRY_RUN=1   # CRITICAL: never run real apt in tests
    export LOG_DIR="${TMPROOT}/log"
    export LOG_RUN_FILE="${LOG_DIR}/run.log"
    export LOG_ERR_FILE="${LOG_DIR}/err.log"
    export LOG_SUMMARY="${LOG_DIR}/summary.txt"
    mkdir -p "$LOG_DIR"
    : >"$LOG_RUN_FILE"; : >"$LOG_ERR_FILE"; : >"$LOG_SUMMARY"

    # shellcheck source=/dev/null
    source "$LIB_DIR/logger.sh"
    # shellcheck source=/dev/null
    source "$LIB_DIR/detectors.sh"
    # shellcheck source=/dev/null
    source "$LIB_DIR/backup.sh"
    # shellcheck source=/dev/null
    source "$LIB_DIR/prereq.sh"

    BACKUP_DIR="${TMPROOT}/backups"
    BACKUP_MANIFEST="${BACKUP_DIR}/manifest.json"
    mkdir -p "$BACKUP_DIR"
    chmod 700 "$BACKUP_DIR"
    : >"$BACKUP_MANIFEST"
    chmod 600 "$BACKUP_MANIFEST"
}

teardown() {
    rm -rf "$TMPROOT"
}

# -----------------------------------------------------------------------------
# Module structure
# -----------------------------------------------------------------------------

@test "prereq.sh: loads after logger+detectors+backup" {
    [ "$_PREREQ_LOADED" = "1" ]
}

@test "PREREQ_APT_PKGS: contains expected packages" {
    [[ " ${PREREQ_APT_PKGS[*]} " == *" libpcsclite1 "* ]]
    [[ " ${PREREQ_APT_PKGS[*]} " == *" pcscd "* ]]
    [[ " ${PREREQ_APT_PKGS[*]} " == *" opensc-pkcs11 "* ]]
    [[ " ${PREREQ_APT_PKGS[*]} " == *" libccid "* ]]
    [[ " ${PREREQ_APT_PKGS[*]} " == *" libeac3 "* ]]
    [[ " ${PREREQ_APT_PKGS[*]} " == *" jq "* ]]
}

@test "PREREQ_APT_PKGS: has at least 6 packages" {
    [ "${#PREREQ_APT_PKGS[@]}" -ge 6 ]
}

# -----------------------------------------------------------------------------
# prereq_run in dry-run mode — must not modify system
# -----------------------------------------------------------------------------

@test "prereq_run (dry-run): doesn't actually call apt-get" {
    # If our function called real apt-get, this test machine state would change.
    # We rely on log_cmd respecting LOG_DRY_RUN=1 (verified in logger tests).
    # Here we just check that prereq_run completes without error in dry-run.
    run prereq_run
    [ "$status" -eq 0 ]
}

@test "prereq_run (dry-run): logs intentions to run.log" {
    prereq_run
    grep -q "apt-зависимостей" "$LOG_RUN_FILE"
    grep -q "CA-сертификатов" "$LOG_RUN_FILE"
}

@test "prereq_run: writes summary entry" {
    prereq_run
    grep -q "Stage 1 (prereq)" "$LOG_SUMMARY"
}
