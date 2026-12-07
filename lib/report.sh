#!/usr/bin/env bash
# =============================================================================
# lib/report.sh — Stage 9: Final report
# =============================================================================
# This stage runs LAST, after all other stages. It:
#   1. Prepends a header to summary.txt with deploy info (id, version, host,
#      timestamp, mode, log/backup paths)
#   2. Appends a "Next steps" section with manual operations the admin still
#      needs to perform (configure ЭДО in 1С Configurator, install commercial
#      license if Trial running out, etc.)
#   3. Appends a final "Result" line — OK / WITH WARNINGS / FAILED
#
# Logic for Result line:
#   OK             — errors.log is empty
#   WITH WARNINGS  — errors.log non-empty but install.sh did not fatal-exit
#   FAILED         — install.sh fatal-exited (this stage wouldn't even run)
#
# Why a separate stage instead of just expanding log_summary calls:
#   - The header needs runtime info (final timestamp, total duration) only
#     known at the end
#   - "Next steps" depends on what was installed AND what was skipped
#   - Manual reminders should be at the end where humans see them last
# =============================================================================

[[ "${_LOGGER_LOADED:-}" != "1" ]] && { echo "FATAL: needs logger" >&2; exit 1; }

readonly _REPORT_LOADED=1

# -----------------------------------------------------------------------------
# report_generate
#   Generate final summary.txt by prepending header and appending next-steps.
#   Reads existing summary content (already filled by other stages via
#   log_summary), wraps it with header/footer in a temp file, then atomically
#   replaces the original.
#
# Args (passed from install.sh main):
#   $1 — start_time (Unix epoch when the run started, for duration calc)
#   $2 — start_iso (ISO timestamp string for header)
#   $3 — skip_keys (1 if --skip-keys was set, 0 otherwise)
#   $4 — skip_certs (1 if --skip-certs)
#   $5 — skip_passwords (1 if --skip-passwords)
# -----------------------------------------------------------------------------
report_generate() {
    local start_time="${1:-0}"
    local start_iso="${2:-unknown}"
    local skip_keys="${3:-0}"
    local skip_certs="${4:-0}"
    local skip_passwords="${5:-0}"

    if (( ${LOG_DRY_RUN:-0} )); then
        log_info "[DRY-RUN] would generate final report"
        return 0
    fi

    : "${LOG_SUMMARY:?report_generate requires LOG_SUMMARY set by log_init}"
    : "${LOG_ERR_FILE:?report_generate requires LOG_ERR_FILE}"
    : "${DEPLOY_ID:?report_generate requires DEPLOY_ID}"

    log_info "Генерация финального отчёта..."

    local now end_iso duration result hostname version mode_text
    now=$(date +%s)
    end_iso=$(date '+%Y-%m-%d %H:%M:%S %z')
    duration=$(( now - start_time ))
    hostname=$(hostname 2>/dev/null || echo unknown)
    # VERSION_STATIC is declared in install.sh main scope
    version="${VERSION_STATIC:-unknown}"

    # Bug 2 fix: explicit conditional, not parameter expansion shenanigans
    if (( ${LOG_DRY_RUN:-0} )); then
        mode_text="dry-run"
    else
        mode_text="apply"
    fi

    if [[ -s "$LOG_ERR_FILE" ]]; then
        result="WITH WARNINGS (см. errors.log)"
    else
        result="OK"
    fi

    # Build header in a temp file, then concatenate with existing summary
    local tmp_header tmp_combined
    tmp_header=$(mktemp)
    tmp_combined=$(mktemp)

    # Bug 1 fix: printf %-Ns aligns by BYTE count, but Cyrillic in UTF-8 is
    # 2 bytes per character — so a label like "Версия агента" (13 chars / 25
    # bytes) would overflow a `%-22s` field. Use a helper that pads in
    # actual visible characters.
    {
        printf '================================================================\n'
        printf 'CryptoPro 1С Auto-Deploy — Отчёт о развёртывании\n'
        printf '================================================================\n'
        printf '\n'
        _report_kv "Deploy ID"        "$DEPLOY_ID"
        _report_kv "Версия агента"    "$version"
        _report_kv "Хост"             "$hostname"
        _report_kv "Режим"            "$mode_text"
        _report_kv "Начало"           "$start_iso"
        _report_kv "Окончание"        "$end_iso"
        _report_kv "Длительность"     "${duration} сек"
        _report_kv "Лог-каталог"      "${LOG_DIR:-?}"
        # Bug 3 fix: backup_init already writes "Backup dir" via log_summary.
        # Don't duplicate it here.
        printf '\n'
    } >"$tmp_header"

    # Concatenate: header + existing summary content
    cat "$tmp_header" "$LOG_SUMMARY" >"$tmp_combined"

    # Append "Next steps" section
    {
        printf '\n=== Следующие шаги (требуют ручного вмешательства) ===\n'
        _report_next_steps "$skip_keys" "$skip_certs" "$skip_passwords"
        printf '\n=== Итог ===\n'
        _report_kv "Результат" "$result"
        printf '\n'
        printf 'Полные логи: %s/run.log\n' "${LOG_DIR:-?}"
        if [[ -s "$LOG_ERR_FILE" ]]; then
            printf 'Ошибки/предупреждения: %s/errors.log\n' "${LOG_DIR:-?}"
        fi
    } >>"$tmp_combined"

    # Atomic replace
    mv "$tmp_combined" "$LOG_SUMMARY"
    chmod 640 "$LOG_SUMMARY" 2>/dev/null || true
    rm -f "$tmp_header"

    log_info "Финальный отчёт записан: $LOG_SUMMARY"
    log_info "Результат: $result"
}

# -----------------------------------------------------------------------------
# Internal: print a key/value line with character-aware padding.
# `printf %-Ns` and `${#var}` count BYTES; in UTF-8 Cyrillic letters take
# 2 bytes each, which breaks alignment for Russian labels. Use `wc -m`
# with C.UTF-8 locale to count visible characters reliably.
# -----------------------------------------------------------------------------
_report_kv() {
    local key="$1"
    local value="$2"
    local pad_to=20
    local key_len pad_len
    key_len=$(LC_ALL=C.UTF-8 printf '%s' "$key" | LC_ALL=C.UTF-8 wc -m)
    pad_len=$(( pad_to - key_len ))
    (( pad_len < 1 )) && pad_len=1
    printf '  %s%*s: %s\n' "$key" "$pad_len" "" "$value"
}

# -----------------------------------------------------------------------------
# Internal: print "Next steps" lines based on what was skipped/done.
# Stage-specific advice is appended in priority order.
# -----------------------------------------------------------------------------
_report_next_steps() {
    local skip_keys="$1"
    local skip_certs="$2"
    local skip_passwords="$3"

    local n=1

    # If passwords skipped — extended manual instructions because csptest
    # -passwd cannot be safely automated in CryptoPro 5.0 R3 (hangs ignoring
    # SIGTERM, requires SIGKILL which risks container corruption).
    if (( skip_passwords )); then
        printf '  %d. Установка паролей контейнеров (РУЧНАЯ ОПЕРАЦИЯ):\n' "$n"
        printf '\n'
        printf '     ВАЖНО: csptest -passwd не работает non-interactively\n'
        printf '     в CryptoPro 5.0 R3 (зависает, игнорирует SIGTERM,\n'
        printf '     требует kill -9 → риск порчи контейнера).\n'
        printf '     Команды ниже выполнять ТОЛЬКО в живом TTY.\n'
        printf '\n'
        printf '     ШАГ 1. Получить состояние всех контейнеров:\n'
        printf '       sudo -u %s /opt/cprocsp/bin/amd64/csptest \\\n' "${SRV_USER:-usr1cv8}"
        printf '         -keyset -enum_containers -fqcn -verifycontext\n'
        printf '\n'
        printf '     ШАГ 2. Для каждого контейнера проверить наличие пароля:\n'
        printf '       sudo -u %s /opt/cprocsp/bin/amd64/csptest \\\n' "${SRV_USER:-usr1cv8}"
        printf "         -passwd -container '<FQCN>' -pininfo\n"
        printf '       Ожидаемый вывод:\n'
        printf '         "No password needed"  → пароля нет, можно установить\n'
        printf '         "Passwd needed..."    → уже с паролем, потребуется старый\n'
        printf '\n'
        printf '     ШАГ 3a. Установить пароль на контейнер БЕЗ пароля:\n'
        printf '       sudo -u %s /opt/cprocsp/bin/amd64/csptest \\\n' "${SRV_USER:-usr1cv8}"
        printf "         -passwd -container '<FQCN>' -change '<NEW_PIN>'\n"
        printf '\n'
        printf '     ШАГ 3b. Сменить существующий пароль (нужен старый):\n'
        printf '       sudo -u %s /opt/cprocsp/bin/amd64/csptest \\\n' "${SRV_USER:-usr1cv8}"
        printf "         -passwd -container '<FQCN>' \\\n"
        printf "         -change '<NEW_PIN>' -passwd '<OLD_PIN>'\n"
        printf '\n'
        printf '     ШАГ 4. Подтвердить изменение (read-only, безопасно):\n'
        printf '       sudo -u %s /opt/cprocsp/bin/amd64/csptest \\\n' "${SRV_USER:-usr1cv8}"
        printf "         -passwd -container '<FQCN>' -pininfo\n"
        printf '\n'
        printf '     ⚠️  ЕСЛИ ПРОЦЕСС ЗАВИС:\n'
        printf '       - Откройте вторую SSH-сессию\n'
        printf '       - Найдите PID: ps aux | grep csptest | grep -v grep\n'
        printf '       - Убейте через: sudo kill -9 <PID>\n'
        printf '       - Проверьте контейнер целостность:\n'
        printf '           sudo -u %s csptest -keyset -enum_containers \\\n' "${SRV_USER:-usr1cv8}"
        printf '             -fqcn -verifycontext\n'
        printf '\n'
        n=$((n + 1))
    fi

    # If certs skipped — admin must install them manually or use second pass
    if (( skip_certs )); then
        printf '  %d. Установить сертификаты вручную или повторным прогоном:\n' "$n"
        printf '     sudo -u %s /opt/cprocsp/bin/amd64/certmgr \\\n' "${SRV_USER:-usr1cv8}"
        printf '       -inst -file <cert.cer> -store uMy\n'
        n=$((n + 1))
    fi

    # If keys skipped — same
    if (( skip_keys )); then
        printf '  %d. Импорт ключевых контейнеров был пропущен.\n' "$n"
        printf '     Скопировать вручную в /var/opt/cprocsp/keys/%s/\n' "${SRV_USER:-usr1cv8}"
        n=$((n + 1))
    fi

    # Always: configure ЭДО in 1С Configurator (cannot be automated)
    printf '  %d. Настроить ЭДО в Конфигураторе 1С (требует Конфигуратор):\n' "$n"
    printf '     - Запустить 1С:Конфигуратор\n'
    printf '     - Открыть базу → "ЭДО" → "Настройки ЭДО"\n'
    printf '     - Связать организации с импортированными контейнерами\n'
    printf '     - Тестовая отправка УПД через тестовый канал\n'
    n=$((n + 1))

    # License reminder (if commercial key not installed yet)
    printf '  %d. Если коммерческий лицензионный ключ ещё не установлен:\n' "$n"
    printf '     - Trial действует 90 дней с момента установки CryptoPro\n'
    printf '     - Купить ключ на https://cryptopro.ru\n'
    printf '     - Установить: sudo /opt/cprocsp/sbin/amd64/cpconfig \\\n'
    printf '         -license -set "<KEY>"\n'
    n=$((n + 1))

    # Restart of 1С service may still be needed (we may not have done it
    # depending on flag config, install.sh main handles that)
    printf '  %d. Перезапустить службу 1С (если ещё не сделано в install.sh):\n' "$n"
    printf '     sudo systemctl restart srv1cv8-<version>@default.service\n'
}
