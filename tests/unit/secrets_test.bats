#!/usr/bin/env bats
# =============================================================================
# tests/unit/secrets_test.bats — Unit tests for lib/secrets.sh
# =============================================================================
# Run: bats tests/unit/secrets_test.bats
# =============================================================================

setup() {
    LIB_DIR="$BATS_TEST_DIRNAME/../../lib"

    # Override SECRETS_DIR base for tests (don't pollute /run)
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
    source "$LIB_DIR/secrets.sh"

    # Override SECRETS_DIR to avoid touching /run in tests
    SECRETS_DIR="${TMPROOT}/secrets"
    mkdir -p "$SECRETS_DIR"
    chmod 700 "$SECRETS_DIR"
}

teardown() {
    rm -rf "$TMPROOT"
}

# -----------------------------------------------------------------------------
# secret_to_tmpfile
# -----------------------------------------------------------------------------

@test "secret_to_tmpfile: creates file with correct content" {
    pwfile=$(secret_to_tmpfile "MyP@ssw0rd!")
    [ -f "$pwfile" ]
    content=$(cat "$pwfile")
    [ "$content" = "MyP@ssw0rd!" ]
}

@test "secret_to_tmpfile: file has chmod 600" {
    pwfile=$(secret_to_tmpfile "test")
    mode=$(stat -c '%a' "$pwfile")
    [ "$mode" = "600" ]
}

@test "secret_to_tmpfile: no trailing newline" {
    pwfile=$(secret_to_tmpfile "abc")
    size=$(stat -c '%s' "$pwfile")
    [ "$size" = "3" ]
}

@test "secret_to_tmpfile: each call returns unique path" {
    a=$(secret_to_tmpfile "foo")
    b=$(secret_to_tmpfile "bar")
    [ "$a" != "$b" ]
}

# -----------------------------------------------------------------------------
# validate_passwords_file
# -----------------------------------------------------------------------------

@test "validate_passwords_file: missing file → fails" {
    run validate_passwords_file "$TMPROOT/nope.json"
    [ "$status" -eq 1 ]
}

@test "validate_passwords_file: world-readable file → fails" {
    pwfile="$TMPROOT/wide.json"
    cat >"$pwfile" <<'EOF'
{"version":1,"containers":[{"name":"x","password":"y"}]}
EOF
    chmod 644 "$pwfile"
    run validate_passwords_file "$pwfile"
    [ "$status" -eq 1 ]
}

@test "validate_passwords_file: invalid JSON → fails" {
    pwfile="$TMPROOT/bad.json"
    echo "not json {" >"$pwfile"
    chmod 600 "$pwfile"
    run validate_passwords_file "$pwfile"
    [ "$status" -eq 1 ]
}

@test "validate_passwords_file: missing version → fails" {
    pwfile="$TMPROOT/noversion.json"
    cat >"$pwfile" <<'EOF'
{"containers":[]}
EOF
    chmod 600 "$pwfile"
    run validate_passwords_file "$pwfile"
    [ "$status" -eq 1 ]
}

@test "validate_passwords_file: wrong version → fails" {
    pwfile="$TMPROOT/v2.json"
    cat >"$pwfile" <<'EOF'
{"version":2,"containers":[]}
EOF
    chmod 600 "$pwfile"
    run validate_passwords_file "$pwfile"
    [ "$status" -eq 1 ]
}

@test "validate_passwords_file: empty container name → fails" {
    pwfile="$TMPROOT/emptyname.json"
    cat >"$pwfile" <<'EOF'
{"version":1,"containers":[{"name":"","password":"x"}]}
EOF
    chmod 600 "$pwfile"
    run validate_passwords_file "$pwfile"
    [ "$status" -eq 1 ]
}

@test "validate_passwords_file: empty password → fails" {
    pwfile="$TMPROOT/emptypwd.json"
    cat >"$pwfile" <<'EOF'
{"version":1,"containers":[{"name":"foo","password":""}]}
EOF
    chmod 600 "$pwfile"
    run validate_passwords_file "$pwfile"
    [ "$status" -eq 1 ]
}

@test "validate_passwords_file: duplicate names → fails" {
    pwfile="$TMPROOT/dup.json"
    cat >"$pwfile" <<'EOF'
{"version":1,"containers":[
    {"name":"foo","password":"a"},
    {"name":"foo","password":"b"}
]}
EOF
    chmod 600 "$pwfile"
    run validate_passwords_file "$pwfile"
    [ "$status" -eq 1 ]
}

@test "validate_passwords_file: valid file → passes" {
    pwfile="$TMPROOT/good.json"
    cat >"$pwfile" <<'EOF'
{"version":1,"containers":[
    {"name":"\\\\.\\HDIMAGE\\abc копия","password":"P@ss1","comment":"test1"},
    {"name":"\\\\.\\HDIMAGE\\def копия","password":"P@ss2"}
]}
EOF
    chmod 600 "$pwfile"
    run validate_passwords_file "$pwfile"
    [ "$status" -eq 0 ]
}

# -----------------------------------------------------------------------------
# read_password
# -----------------------------------------------------------------------------

@test "read_password: returns correct password for container" {
    pwfile="$TMPROOT/rp.json"
    cat >"$pwfile" <<'EOF'
{"version":1,"containers":[
    {"name":"alpha","password":"first-secret"},
    {"name":"beta","password":"second-secret"}
]}
EOF
    chmod 600 "$pwfile"

    result=$(read_password "$pwfile" "beta")
    [ "$result" = "second-secret" ]
}

@test "read_password: missing container → fails" {
    pwfile="$TMPROOT/rp2.json"
    cat >"$pwfile" <<'EOF'
{"version":1,"containers":[{"name":"foo","password":"x"}]}
EOF
    chmod 600 "$pwfile"

    run read_password "$pwfile" "nope"
    [ "$status" -eq 1 ]
}

# -----------------------------------------------------------------------------
# cleanup_secrets
# -----------------------------------------------------------------------------

@test "cleanup_secrets: removes SECRETS_DIR and contents" {
    pwfile=$(secret_to_tmpfile "wipeme")
    [ -f "$pwfile" ]
    cleanup_secrets
    [ ! -d "$SECRETS_DIR" ]
}

@test "cleanup_secrets: idempotent (safe to call when dir doesn't exist)" {
    rm -rf "$SECRETS_DIR"
    run cleanup_secrets
    [ "$status" -eq 0 ]
}

@test "cleanup_secrets: idempotent (safe to call twice)" {
    secret_to_tmpfile "x" >/dev/null
    cleanup_secrets
    run cleanup_secrets
    [ "$status" -eq 0 ]
}
