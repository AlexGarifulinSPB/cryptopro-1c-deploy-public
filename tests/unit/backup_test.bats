#!/usr/bin/env bats
# =============================================================================
# tests/unit/backup_test.bats — Unit tests for lib/backup.sh
# =============================================================================
# Run: bats tests/unit/backup_test.bats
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

    # shellcheck source=/dev/null
    source "$LIB_DIR/logger.sh"
    # shellcheck source=/dev/null
    source "$LIB_DIR/backup.sh"

    # Override BACKUP_DIR — don't touch /root in tests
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
# backup_path
# -----------------------------------------------------------------------------

@test "backup_path: missing source → returns 1, doesn't fail" {
    run backup_path "/nonexistent/path" "test reason"
    [ "$status" -eq 1 ]
}

@test "backup_path: file → copies to backup with hashed name" {
    src="${TMPROOT}/source.txt"
    echo "hello" >"$src"

    backup_path "$src" "test backup"
    # Find the backed-up file (will have hash_source.txt name)
    found=$(find "$BACKUP_DIR" -name "*_source.txt" -type f)
    [ -n "$found" ]
    content=$(cat "$found")
    [ "$content" = "hello" ]
}

@test "backup_path: file → manifest entry written" {
    src="${TMPROOT}/file.txt"
    echo "x" >"$src"
    backup_path "$src" "reason1"

    [ -s "$BACKUP_MANIFEST" ]
    grep -q '"kind":"path"' "$BACKUP_MANIFEST"
    grep -q '"reason":"reason1"' "$BACKUP_MANIFEST"
}

@test "backup_path: directory → tar.gz created" {
    srcdir="${TMPROOT}/data"
    mkdir -p "$srcdir/sub"
    echo "a" >"$srcdir/file1"
    echo "b" >"$srcdir/sub/file2"

    backup_path "$srcdir" "dir backup"
    found=$(find "$BACKUP_DIR" -name "*_data.tar.gz" -type f)
    [ -n "$found" ]
    # Verify archive contents
    tar tzf "$found" | grep -q "data/file1"
    tar tzf "$found" | grep -q "data/sub/file2"
}

@test "backup_path: backed-up file has chmod 600" {
    src="${TMPROOT}/perm.txt"
    echo "data" >"$src"
    backup_path "$src" "test"
    found=$(find "$BACKUP_DIR" -name "*_perm.txt" -type f)
    mode=$(stat -c '%a' "$found")
    [ "$mode" = "600" ]
}

@test "backup_path: manifest contains sha256 of artifact" {
    src="${TMPROOT}/sha.txt"
    echo "content" >"$src"
    backup_path "$src" "sha test"
    grep -qE '"sha256":"[a-f0-9]{64}"' "$BACKUP_MANIFEST"
}

# -----------------------------------------------------------------------------
# backup_command_output
# -----------------------------------------------------------------------------

@test "backup_command_output: captures stdout+stderr" {
    backup_command_output "test cmd" bash -c 'echo out; echo err >&2; exit 0'
    found=$(find "$BACKUP_DIR" -name "cmd_*.txt" -type f)
    [ -n "$found" ]
    content=$(cat "$found")
    [[ "$content" == *"out"* ]]
    [[ "$content" == *"err"* ]]
}

@test "backup_command_output: records exit code in manifest" {
    backup_command_output "fail cmd" bash -c 'exit 42' || true
    grep -q '"exit_code":42' "$BACKUP_MANIFEST"
}

@test "backup_command_output: preserves command string in manifest" {
    backup_command_output "ls test" ls -la /tmp
    grep -q '"cmd":"ls -la /tmp"' "$BACKUP_MANIFEST"
}

# -----------------------------------------------------------------------------
# manifest is JSON Lines (one valid JSON per line)
# -----------------------------------------------------------------------------

@test "manifest: each line is valid JSON" {
    src1="${TMPROOT}/a.txt"
    src2="${TMPROOT}/b.txt"
    echo "1" >"$src1"
    echo "2" >"$src2"
    backup_path "$src1" "first"
    backup_path "$src2" "second"
    backup_command_output "cmd test" echo hello

    while IFS= read -r line; do
        [ -n "$line" ] || continue
        echo "$line" | jq -e '.' >/dev/null
    done <"$BACKUP_MANIFEST"
}
