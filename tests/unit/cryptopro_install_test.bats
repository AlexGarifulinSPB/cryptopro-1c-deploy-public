#!/usr/bin/env bats
# =============================================================================
# tests/unit/cryptopro_install_test.bats — Unit tests for cryptopro-install.sh
# =============================================================================
# We test:
#   - Module loads, constants defined
#   - Behavior when distrib path is empty/missing (validation)
#   - Dry-run completes without modifying system
#   - Idempotency check works (skips if already installed)
#
# Real install isn't tested here — requires root + actual .tgz file + would
# leave system in modified state. That's verified manually on <your-host>.
# =============================================================================

setup() {
    LIB_DIR="$BATS_TEST_DIRNAME/../../lib"

    TMPROOT=$(mktemp -d)
    export DEPLOY_ID="test_$$"
    export LOG_DRY_RUN=1   # CRITICAL: never run real dpkg in tests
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
    source "$LIB_DIR/cryptopro-install.sh"

    BACKUP_DIR="${TMPROOT}/backups"
    BACKUP_MANIFEST="${BACKUP_DIR}/manifest.json"
    mkdir -p "$BACKUP_DIR"
    chmod 700 "$BACKUP_DIR"
    : >"$BACKUP_MANIFEST"
    chmod 600 "$BACKUP_MANIFEST"

    # Create a fake distrib file (empty tgz) for tests that need a path
    FAKE_DISTRIB="${TMPROOT}/fake.tgz"
    tar czf "$FAKE_DISTRIB" -C / dev/null 2>/dev/null || touch "$FAKE_DISTRIB"
}

teardown() {
    rm -rf "$TMPROOT"
}

# -----------------------------------------------------------------------------
# Module structure
# -----------------------------------------------------------------------------

@test "cryptopro-install.sh: loads after deps" {
    [ "$_CRYPTOPRO_INSTALL_LOADED" = "1" ]
}

@test "constants: CRYPTOPRO_EXTRACT_DIR is defined" {
    [ -n "$CRYPTOPRO_EXTRACT_DIR" ]
    [ "$CRYPTOPRO_EXTRACT_DIR" = "/tmp/cprocsp_install" ]
}

@test "constants: CRYPTOPRO_EXTRACTED_SUBDIR is defined" {
    [ "$CRYPTOPRO_EXTRACTED_SUBDIR" = "linux-amd64_deb" ]
}

# -----------------------------------------------------------------------------
# Argument validation
# -----------------------------------------------------------------------------

@test "cryptopro_install_run: empty distrib → fatal" {
    run cryptopro_install_run ""
    [ "$status" -ne 0 ]
    grep -q "не задан" "$LOG_ERR_FILE"
}

@test "cryptopro_install_run: missing distrib → fatal" {
    run cryptopro_install_run "/nonexistent/path/distrib.tgz"
    [ "$status" -ne 0 ]
    grep -q "не найден" "$LOG_ERR_FILE"
}

# -----------------------------------------------------------------------------
# Dry-run path
# -----------------------------------------------------------------------------

@test "cryptopro_install_run (dry-run): doesn't actually install" {
    run cryptopro_install_run "$FAKE_DISTRIB"
    # Should succeed (dry-run skips real ops) — assuming CryptoPro NOT installed in test env
    # If it IS installed, idempotency check returns 0 even faster.
    [ "$status" -eq 0 ]
}

@test "cryptopro_install_run (dry-run): logs intent to extract" {
    cryptopro_install_run "$FAKE_DISTRIB"
    grep -q "Распаковка дистрибутива" "$LOG_RUN_FILE" || \
        grep -q "уже установлен" "$LOG_RUN_FILE"   # alt: idempotency hit
}

@test "cryptopro_install_run (dry-run): writes summary entry" {
    cryptopro_install_run "$FAKE_DISTRIB"
    grep -qE "Stage 2 \(cryptopro\)" "$LOG_SUMMARY"
}
