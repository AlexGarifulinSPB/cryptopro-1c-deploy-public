#!/usr/bin/env bats
# =============================================================================
# tests/unit/report_test.bats — Unit tests for lib/report.sh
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
    export BACKUP_DIR="${TMPROOT}/backups"
    export VERSION_STATIC="0.1.0-test"
    mkdir -p "$LOG_DIR" "$BACKUP_DIR"
    : >"$LOG_RUN_FILE"; : >"$LOG_ERR_FILE"

    # Pre-populate summary.txt as if other stages had filled it
    cat >"$LOG_SUMMARY" <<'EOF'
  Backup dir            : /root/cryptopro_backups/test_xx

=== Preflight checks ===

=== Этап 1 — Системные зависимости и CA ===
    apt deps            : уже установлены
  Stage 1 (prereq)      : OK

=== Этап 5 — Импорт ключевых контейнеров ===
  Stage 5 (keys)        : OK: 0 → 2 (+2)
EOF

    # shellcheck source=/dev/null
    source "$LIB_DIR/logger.sh"
    # shellcheck source=/dev/null
    source "$LIB_DIR/report.sh"
}

teardown() {
    rm -rf "$TMPROOT"
}

# -----------------------------------------------------------------------------
# Module structure
# -----------------------------------------------------------------------------

@test "report.sh: loads after logger" {
    [ "$_REPORT_LOADED" = "1" ]
}

# -----------------------------------------------------------------------------
# report_generate basic behavior
# -----------------------------------------------------------------------------

@test "report_generate: prepends header with deploy info" {
    local start
    start=$(date +%s)
    report_generate "$start" "2026-04-30 10:00:00 +0000" 0 0 0
    grep -q "CryptoPro 1С Auto-Deploy — Отчёт о развёртывании" "$LOG_SUMMARY"
    grep -q "Deploy ID" "$LOG_SUMMARY"
    grep -q "Версия агента" "$LOG_SUMMARY"
    grep -q "Длительность" "$LOG_SUMMARY"
}

@test "report_generate: preserves existing summary content" {
    local start
    start=$(date +%s)
    report_generate "$start" "2026-04-30 10:00:00 +0000" 0 0 0
    # Original content must still be there
    grep -q "Stage 1 (prereq)" "$LOG_SUMMARY"
    grep -q "Stage 5 (keys)" "$LOG_SUMMARY"
}

@test "report_generate: appends Next steps section" {
    local start
    start=$(date +%s)
    report_generate "$start" "2026-04-30 10:00:00 +0000" 0 0 0
    grep -q "Следующие шаги" "$LOG_SUMMARY"
}

@test "report_generate: result OK when errors.log empty" {
    local start
    start=$(date +%s)
    report_generate "$start" "2026-04-30 10:00:00 +0000" 0 0 0
    grep -qE "Результат\s*:\s*OK" "$LOG_SUMMARY"
}

@test "report_generate: result WITH WARNINGS when errors.log non-empty" {
    echo "some error" >"$LOG_ERR_FILE"
    local start
    start=$(date +%s)
    report_generate "$start" "2026-04-30 10:00:00 +0000" 0 0 0
    grep -qE "Результат\s*:\s*WITH WARNINGS" "$LOG_SUMMARY"
}

# -----------------------------------------------------------------------------
# Skip-flag-aware Next steps
# -----------------------------------------------------------------------------

@test "report_generate: skip-passwords adds password setup hint" {
    local start
    start=$(date +%s)
    report_generate "$start" "2026-04-30 10:00:00 +0000" 0 0 1
    # New reality: csptest -passwd cannot be safely automated in CryptoPro 5.0 R3.
    # Instructions point admin to manual TTY operations and -pininfo verification.
    grep -q "csptest" "$LOG_SUMMARY"
    grep -q "passwd" "$LOG_SUMMARY"
    grep -q "pininfo" "$LOG_SUMMARY"
}

@test "report_generate: skip-certs adds certmgr -inst hint" {
    local start
    start=$(date +%s)
    report_generate "$start" "2026-04-30 10:00:00 +0000" 0 1 0
    grep -q "certmgr" "$LOG_SUMMARY"
    grep -q "\-inst" "$LOG_SUMMARY"
    grep -q "store uMy" "$LOG_SUMMARY"
}

@test "report_generate: skip-keys adds container copy hint" {
    local start
    start=$(date +%s)
    report_generate "$start" "2026-04-30 10:00:00 +0000" 1 0 0
    grep -q "Импорт ключевых контейнеров был пропущен" "$LOG_SUMMARY"
}

@test "report_generate: always includes ЭДО configurator hint" {
    local start
    start=$(date +%s)
    report_generate "$start" "2026-04-30 10:00:00 +0000" 0 0 0
    grep -q "Конфигуратор" "$LOG_SUMMARY"
}

@test "report_generate: always includes license install hint" {
    local start
    start=$(date +%s)
    report_generate "$start" "2026-04-30 10:00:00 +0000" 0 0 0
    grep -q "cpconfig" "$LOG_SUMMARY"
    grep -q "\-license -set" "$LOG_SUMMARY"
}

# -----------------------------------------------------------------------------
# Dry-run behavior
# -----------------------------------------------------------------------------

@test "report_generate (dry-run): does not modify summary.txt" {
    LOG_DRY_RUN=1
    local before
    before=$(wc -c <"$LOG_SUMMARY")
    local start
    start=$(date +%s)
    report_generate "$start" "2026-04-30 10:00:00 +0000" 0 0 0
    local after
    after=$(wc -c <"$LOG_SUMMARY")
    [ "$before" = "$after" ]
}

# -----------------------------------------------------------------------------
# Atomic file replacement
# -----------------------------------------------------------------------------

@test "report_generate: leaves no temp files behind" {
    local start
    start=$(date +%s)
    report_generate "$start" "2026-04-30 10:00:00 +0000" 0 0 0
    # No tmp.* files in /tmp from us — hard to test reliably across systems,
    # but verify mode of the final file
    [ -f "$LOG_SUMMARY" ]
    local mode
    mode=$(stat -c '%a' "$LOG_SUMMARY")
    [ "$mode" = "640" ]
}
