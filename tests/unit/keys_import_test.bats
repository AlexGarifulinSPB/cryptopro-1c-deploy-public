#!/usr/bin/env bats
# =============================================================================
# tests/unit/keys_import_test.bats — Unit tests for keys-import.sh
# =============================================================================
# Real container imports require root + actual containers. Tested manually
# on <your-host>. Here we test:
#   - Module loads, constants defined
#   - Input validation (missing/empty args, missing dirs, no containers)
#   - Container-detection by presence of name.key
#   - Dry-run completes without modifying system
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

    # Override target base — never touch real /var/opt/cprocsp
    export KEYS_TARGET_BASE="${TMPROOT}/keys-target"
    mkdir -p "$KEYS_TARGET_BASE"

    # Fake csptest that always returns 0 containers
    export CSPTEST_BIN="${TMPROOT}/fake-csptest"
    cat >"$CSPTEST_BIN" <<'EOF'
#!/bin/sh
exit 0
EOF
    chmod +x "$CSPTEST_BIN"

    # shellcheck source=/dev/null
    source "$LIB_DIR/logger.sh"
    # shellcheck source=/dev/null
    source "$LIB_DIR/detectors.sh"
    # shellcheck source=/dev/null
    source "$LIB_DIR/backup.sh"
    # shellcheck source=/dev/null
    source "$LIB_DIR/keys-import.sh"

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

# Helper: create a fake container directory
make_container() {
    local dir="$1"
    mkdir -p "$dir"
    local f
    for f in header.key masks.key masks2.key name.key primary.key primary2.key; do
        echo "fake-$f-data" >"$dir/$f"
    done
}

# -----------------------------------------------------------------------------
# Module structure
# -----------------------------------------------------------------------------

@test "keys-import.sh: loads after deps" {
    [ "$_KEYS_IMPORT_LOADED" = "1" ]
}

@test "constants: KEYS_REQUIRED_FILES has 6 files" {
    [ "${#KEYS_REQUIRED_FILES[@]}" -eq 6 ]
}

@test "constants: KEYS_TARGET_BASE is overridable" {
    [ "$KEYS_TARGET_BASE" = "${TMPROOT}/keys-target" ]
}

# -----------------------------------------------------------------------------
# Argument validation
# -----------------------------------------------------------------------------

@test "keys_import_run: empty keys_dir → fatal" {
    run keys_import_run "" "usr1cv8"
    [ "$status" -ne 0 ]
}

@test "keys_import_run: empty srv_user → fatal" {
    run keys_import_run "/some/path" ""
    [ "$status" -ne 0 ]
}

@test "keys_import_run: missing keys_dir → fatal" {
    run keys_import_run "/nonexistent/keys" "usr1cv8"
    [ "$status" -ne 0 ]
    grep -q "не существует" "$LOG_ERR_FILE"
}

@test "keys_import_run: keys_dir without containers → fatal" {
    local empty_dir="${TMPROOT}/empty-keys"
    mkdir -p "$empty_dir"
    run keys_import_run "$empty_dir" "usr1cv8"
    [ "$status" -ne 0 ]
    grep -q "не найдено подкаталогов с name.key" "$LOG_ERR_FILE"
}

@test "keys_import_run: keys_dir with subdir but no name.key → fatal" {
    local d="${TMPROOT}/bad-keys"
    mkdir -p "$d/notacontainer"
    echo "x" >"$d/notacontainer/some.txt"
    run keys_import_run "$d" "usr1cv8"
    [ "$status" -ne 0 ]
}

# -----------------------------------------------------------------------------
# Dry-run path (with valid input)
# -----------------------------------------------------------------------------

@test "keys_import_run (dry-run): valid input → succeeds, no real changes" {
    local keys_src="${TMPROOT}/src-keys"
    make_container "${keys_src}/4608"
    make_container "${keys_src}/4864"

    run keys_import_run "$keys_src" "usr1cv8"
    [ "$status" -eq 0 ]
    grep -q "Найдено контейнеров в источнике: 2" "$LOG_RUN_FILE"
}

@test "keys_import_run (dry-run): writes summary" {
    local keys_src="${TMPROOT}/src-keys"
    make_container "${keys_src}/4608"
    keys_import_run "$keys_src" "usr1cv8"
    grep -qE "Stage 5 \(keys\)" "$LOG_SUMMARY"
}

@test "keys_import_run (dry-run): warns on missing files" {
    local keys_src="${TMPROOT}/src-keys"
    mkdir -p "${keys_src}/incomplete"
    # Only name.key present, missing others
    echo "x" >"${keys_src}/incomplete/name.key"

    keys_import_run "$keys_src" "usr1cv8"
    grep -q "не содержит файлы" "$LOG_RUN_FILE"
}
