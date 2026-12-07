#!/usr/bin/env bats
# =============================================================================
# tests/unit/certs_import_test.bats — Unit tests for certs-import.sh
# =============================================================================
# Tests focus on validation, dry-run, and structure. Real certmgr -inst
# requires actual cer files matching imported containers — verified manually
# on <your-host>.
# =============================================================================

setup() {
    LIB_DIR="$BATS_TEST_DIRNAME/../../lib"

    TMPROOT=$(mktemp -d)
    export DEPLOY_ID="test_$$"
    export LOG_DRY_RUN=1
    export LOG_DIR="${TMPROOT}/log"
    export LOG_RUN_FILE="${LOG_DIR}/run.log"
    export LOG_ERR_FILE="${LOG_DIR}/err.log"
    export LOG_SUMMARY="${LOG_DIR}/summary.txt"
    mkdir -p "$LOG_DIR"
    : >"$LOG_RUN_FILE"; : >"$LOG_ERR_FILE"; : >"$LOG_SUMMARY"

    # Fake certmgr so [[ -x ... ]] passes
    export CERTMGR_BIN="${TMPROOT}/fake-certmgr"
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
    source "$LIB_DIR/backup.sh"
    # shellcheck source=/dev/null
    source "$LIB_DIR/certs-import.sh"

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

# Helper: create a fake .cer file (just empty, content not parsed in dry-run)
make_cer() {
    local path="$1"
    mkdir -p "$(dirname "$path")"
    echo "fake-cer-data" >"$path"
}

# -----------------------------------------------------------------------------
# Module structure
# -----------------------------------------------------------------------------

@test "certs-import.sh: loads after deps" {
    [ "$_CERTS_IMPORT_LOADED" = "1" ]
}

@test "CERTMGR_BIN: overridable" {
    [ "$CERTMGR_BIN" = "${TMPROOT}/fake-certmgr" ]
    [ -x "$CERTMGR_BIN" ]
}

# -----------------------------------------------------------------------------
# Argument validation
# -----------------------------------------------------------------------------

@test "certs_import_run: empty certs_dir → fatal" {
    run certs_import_run "" "usr1cv8"
    [ "$status" -ne 0 ]
}

@test "certs_import_run: empty srv_user → fatal" {
    run certs_import_run "/some/path" ""
    [ "$status" -ne 0 ]
}

@test "certs_import_run: missing certs_dir → fatal" {
    run certs_import_run "/nonexistent/certs" "usr1cv8"
    [ "$status" -ne 0 ]
    grep -q "не существует" "$LOG_ERR_FILE"
}

@test "certs_import_run: empty certs_dir → fatal (no .cer files)" {
    local empty_dir="${TMPROOT}/empty-certs"
    mkdir -p "$empty_dir"
    run certs_import_run "$empty_dir" "usr1cv8"
    [ "$status" -ne 0 ]
    grep -q "нет .cer-файлов" "$LOG_ERR_FILE"
}

@test "certs_import_run: dir with non-.cer files → fatal" {
    local d="${TMPROOT}/wrong-ext"
    mkdir -p "$d"
    echo "x" >"$d/cert.pem"
    echo "y" >"$d/cert.crt"
    run certs_import_run "$d" "usr1cv8"
    [ "$status" -ne 0 ]
}

# -----------------------------------------------------------------------------
# Dry-run path
# -----------------------------------------------------------------------------

@test "certs_import_run (dry-run): valid input → succeeds, finds .cer files" {
    local certs="${TMPROOT}/certs"
    make_cer "${certs}/example1.cer"
    make_cer "${certs}/example2.cer"

    run certs_import_run "$certs" "usr1cv8"
    [ "$status" -eq 0 ]
    grep -q "Найдено .cer-файлов: 2" "$LOG_RUN_FILE"
}

@test "certs_import_run (dry-run): logs intent for each cer" {
    local certs="${TMPROOT}/certs"
    make_cer "${certs}/one.cer"
    make_cer "${certs}/two.cer"

    certs_import_run "$certs" "usr1cv8"
    grep -q "one.cer" "$LOG_RUN_FILE"
    grep -q "two.cer" "$LOG_RUN_FILE"
}

@test "certs_import_run (dry-run): writes summary entry" {
    local certs="${TMPROOT}/certs"
    make_cer "${certs}/cert.cer"
    certs_import_run "$certs" "usr1cv8"
    grep -qE "Stage 6 \(certs\)" "$LOG_SUMMARY"
}

@test "certs_import_run: case-insensitive .cer matching (.CER also works)" {
    local certs="${TMPROOT}/certs-mixed"
    make_cer "${certs}/lower.cer"
    make_cer "${certs}/UPPER.CER"
    run certs_import_run "$certs" "usr1cv8"
    [ "$status" -eq 0 ]
    grep -qE "Найдено .cer-файлов: 2" "$LOG_RUN_FILE"
}
