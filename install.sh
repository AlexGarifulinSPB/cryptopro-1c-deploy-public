#!/usr/bin/env bash
# =============================================================================
# install.sh — CryptoPro 1С Auto-Deploy entry point
# =============================================================================
# Usage:
#   sudo bash install.sh --apply \
#     --distrib /path/to/linux-amd64_deb.tgz \
#     --keys-dir /path/to/keys/ \
#     --certs-dir /path/to/certs/ \
#     --user usr1cv8 \
#     --passwords-file /path/to/passwords.json
#
# See README.md for full options.
# =============================================================================

set -euo pipefail

# Static version (kept in sync with VERSION file by hand at release time)
readonly VERSION_STATIC="0.1.0"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly SCRIPT_DIR

# -----------------------------------------------------------------------------
# Source library modules in dependency order
# -----------------------------------------------------------------------------
# shellcheck source=lib/logger.sh
source "${SCRIPT_DIR}/lib/logger.sh"
# shellcheck source=lib/backup.sh
source "${SCRIPT_DIR}/lib/backup.sh"
# shellcheck source=lib/detectors.sh
source "${SCRIPT_DIR}/lib/detectors.sh"
# shellcheck source=lib/secrets.sh
source "${SCRIPT_DIR}/lib/secrets.sh"
# shellcheck source=lib/prereq.sh
source "${SCRIPT_DIR}/lib/prereq.sh"
# shellcheck source=lib/cryptopro-install.sh
source "${SCRIPT_DIR}/lib/cryptopro-install.sh"
# shellcheck source=lib/license.sh
source "${SCRIPT_DIR}/lib/license.sh"
# shellcheck source=lib/keys-import.sh
source "${SCRIPT_DIR}/lib/keys-import.sh"
# shellcheck source=lib/certs-import.sh
source "${SCRIPT_DIR}/lib/certs-import.sh"
# shellcheck source=lib/passwords.sh
source "${SCRIPT_DIR}/lib/passwords.sh"
# shellcheck source=lib/tests.sh
source "${SCRIPT_DIR}/lib/tests.sh"
# shellcheck source=lib/report.sh
source "${SCRIPT_DIR}/lib/report.sh"

# -----------------------------------------------------------------------------
# Globals (filled by parse_args)
# -----------------------------------------------------------------------------
declare -g MODE=""
declare -g DISTRIB_PATH=""
declare -g KEYS_DIR=""
declare -g CERTS_DIR=""
declare -g SRV_USER=""
declare -g PASSWORDS_FILE=""
declare -g SERVICE_NAME=""
declare -g SKIP_KEYS=0
declare -g SKIP_CERTS=0
declare -g SKIP_PASSWORDS=0
declare -g NO_RESTART=0
declare -g FORCE_RESTART=0
declare -g ROLLBACK_ID=""

# =============================================================================
# Help and version
# =============================================================================

print_version() {
    local git_version=""
    if command -v git >/dev/null 2>&1 && [[ -d "${SCRIPT_DIR}/.git" ]]; then
        # shellcheck disable=SC2015  # `cd && git || true` is intentional: empty on failure
        git_version=$(cd "$SCRIPT_DIR" && git describe --tags --dirty --always 2>/dev/null || true)
    fi
    if [[ -n "$git_version" ]]; then
        printf 'cryptopro-1c-deploy %s (%s)\n' "$VERSION_STATIC" "$git_version"
    else
        printf 'cryptopro-1c-deploy %s\n' "$VERSION_STATIC"
    fi
}

print_help() {
    cat <<'EOF'
cryptopro-1c-deploy — CryptoPro CSP + 1С auto-deploy agent for Linux

Usage:
  sudo bash install.sh --apply|--dry-run [options]

Modes (one required):
  --apply                   Execute the deployment
  --dry-run                 Show plan, do not modify the system
  --rollback <deploy-id>    Restore from backup (v0.3+)

Required (or use corresponding --skip-*):
  --distrib <path>          Path to linux-amd64_deb.tgz
  --keys-dir <path>         Directory with key containers
  --certs-dir <path>        Directory with .cer files

Optional:
  --passwords-file <path>   passwords.json (chmod 600). Without it, stage 7
                            runs in detect-only mode and writes per-container
                            instructions to summary.txt
  --user <name>             1С system user (default: auto-detect)
  --service-name <unit>     Explicit systemd unit (e.g. srv1cv8-8.5.1.1302@default.service)
                            Use when multiple 1С versions are installed
  --skip-keys               Skip stage 5 (key import)
  --skip-certs              Skip stage 6 (cert import)
  --skip-passwords          Skip stage 7 entirely
  --no-restart              Do not restart 1С service (manual restart required)
  --force-restart           Restart 1С service without confirmation prompt
  -h, --help                Show this help
  -V, --version             Show version

Examples:
  # First, see what would happen:
  sudo bash install.sh --dry-run --distrib /path/to/distrib.tgz \
      --keys-dir ./keys --certs-dir ./certs \
      --passwords-file ./passwords.json

  # Then run for real:
  sudo bash install.sh --apply --distrib /path/to/distrib.tgz \
      --keys-dir ./keys --certs-dir ./certs \
      --passwords-file ./passwords.json --user usr1cv8

For more details see README.md and docs/PREREQUISITES.md.
EOF
}

# =============================================================================
# Argument parser
# =============================================================================

parse_args() {
    if (( $# == 0 )); then
        print_help
        exit 1
    fi

    while (( $# > 0 )); do
        case "$1" in
            --apply)
                [[ -n "$MODE" ]] && _arg_fatal "Cannot combine --apply with $MODE"
                MODE="apply"
                shift
                ;;
            --dry-run)
                [[ -n "$MODE" ]] && _arg_fatal "Cannot combine --dry-run with $MODE"
                MODE="dry-run"
                shift
                ;;
            --rollback)
                [[ -n "$MODE" ]] && _arg_fatal "Cannot combine --rollback with $MODE"
                MODE="rollback"
                ROLLBACK_ID="${2:-}"
                [[ -z "$ROLLBACK_ID" ]] && _arg_fatal "--rollback requires <deploy-id>"
                shift 2
                ;;
            --distrib)
                [[ -n "$DISTRIB_PATH" ]] && _arg_fatal "Duplicate --distrib"
                DISTRIB_PATH="${2:-}"
                [[ -z "$DISTRIB_PATH" ]] && _arg_fatal "--distrib requires a path"
                shift 2
                ;;
            --keys-dir)
                [[ -n "$KEYS_DIR" ]] && _arg_fatal "Duplicate --keys-dir"
                KEYS_DIR="${2:-}"
                [[ -z "$KEYS_DIR" ]] && _arg_fatal "--keys-dir requires a path"
                shift 2
                ;;
            --certs-dir)
                [[ -n "$CERTS_DIR" ]] && _arg_fatal "Duplicate --certs-dir"
                CERTS_DIR="${2:-}"
                [[ -z "$CERTS_DIR" ]] && _arg_fatal "--certs-dir requires a path"
                shift 2
                ;;
            --user)
                [[ -n "$SRV_USER" ]] && _arg_fatal "Duplicate --user"
                SRV_USER="${2:-}"
                [[ -z "$SRV_USER" ]] && _arg_fatal "--user requires a name"
                shift 2
                ;;
            --passwords-file)
                [[ -n "$PASSWORDS_FILE" ]] && _arg_fatal "Duplicate --passwords-file"
                PASSWORDS_FILE="${2:-}"
                [[ -z "$PASSWORDS_FILE" ]] && _arg_fatal "--passwords-file requires a path"
                shift 2
                ;;
            --service-name)
                [[ -n "$SERVICE_NAME" ]] && _arg_fatal "Duplicate --service-name"
                SERVICE_NAME="${2:-}"
                [[ -z "$SERVICE_NAME" ]] && _arg_fatal "--service-name requires a unit name"
                shift 2
                ;;
            --skip-keys)       SKIP_KEYS=1; shift ;;
            --skip-certs)      SKIP_CERTS=1; shift ;;
            --skip-passwords)  SKIP_PASSWORDS=1; shift ;;
            --no-restart)      NO_RESTART=1; shift ;;
            --force-restart)   FORCE_RESTART=1; shift ;;
            -h|--help)         print_help; exit 0 ;;
            -V|--version)      print_version; exit 0 ;;
            *)                 _arg_fatal "Unknown argument: $1" ;;
        esac
    done

    _validate_args
}

# Local helper: fatal exit before logger is initialized
_arg_fatal() {
    printf 'ERROR: %s\n' "$*" >&2
    printf 'Run with --help for usage.\n' >&2
    exit 1
}

_validate_args() {
    # Mode required
    [[ -z "$MODE" ]] && _arg_fatal "Specify one of: --apply, --dry-run, --rollback <id>"

    # Rollback is a separate flow — skip rest
    if [[ "$MODE" == "rollback" ]]; then
        return 0
    fi

    # Conflicting flags
    if (( SKIP_KEYS )) && [[ -n "$KEYS_DIR" ]]; then
        _arg_fatal "--keys-dir and --skip-keys are mutually exclusive"
    fi
    if (( SKIP_CERTS )) && [[ -n "$CERTS_DIR" ]]; then
        _arg_fatal "--certs-dir and --skip-certs are mutually exclusive"
    fi
    if (( SKIP_PASSWORDS )) && [[ -n "$PASSWORDS_FILE" ]]; then
        _arg_fatal "--passwords-file and --skip-passwords are mutually exclusive"
    fi
    if (( NO_RESTART )) && (( FORCE_RESTART )); then
        _arg_fatal "--no-restart and --force-restart are mutually exclusive"
    fi

    # Required: --distrib always
    [[ -z "$DISTRIB_PATH" ]] && _arg_fatal "Missing --distrib <path>"

    # Required: each artifact dir OR its skip flag
    if [[ -z "$KEYS_DIR" ]] && (( ! SKIP_KEYS )); then
        _arg_fatal "Either --keys-dir or --skip-keys is required"
    fi
    if [[ -z "$CERTS_DIR" ]] && (( ! SKIP_CERTS )); then
        _arg_fatal "Either --certs-dir or --skip-certs is required"
    fi
    if [[ -z "$PASSWORDS_FILE" ]] && (( ! SKIP_PASSWORDS )); then
        # passwords-file is now optional — stage 7 runs in detect-and-instruct
        # mode even without a json file. Note: logger not yet initialized here,
        # so use plain stderr.
        printf 'INFO: passwords-file не указан — этап 7 в режиме detect-only\n' >&2
    fi
}

# =============================================================================
# Preflight checks (after logger is initialized)
# =============================================================================

preflight_checks() {
    log_section "Preflight checks"

    is_root || log_fatal "Скрипт должен запускаться от root (sudo)"

    if ! is_supported_os; then
        log_fatal "ОС не поддерживается: $(get_os_id) $(get_os_version). Поддерживаются Ubuntu 22.04+, Debian 11+"
    fi
    log_info "ОС: $(get_os_id) $(get_os_version) — поддерживается"

    if ! path_readable "$DISTRIB_PATH"; then
        log_fatal "Дистрибутив не найден: $DISTRIB_PATH"
    fi

    if (( ! SKIP_KEYS )); then
        if ! path_readable "$KEYS_DIR"; then
            log_fatal "Каталог ключей не найден: $KEYS_DIR"
        fi
    fi
    if (( ! SKIP_CERTS )); then
        if ! path_readable "$CERTS_DIR"; then
            log_fatal "Каталог сертификатов не найден: $CERTS_DIR"
        fi
    fi
    if (( ! SKIP_PASSWORDS )) && [[ -n "$PASSWORDS_FILE" ]]; then
        # validate_passwords_file is implemented in lib/secrets.sh.
        # Only validate if a file was actually provided — stage 7 also runs
        # in detect-only mode without a json file.
        if ! validate_passwords_file "$PASSWORDS_FILE"; then
            # shellcheck disable=SC2317  # reachable when validate returns 1 in prod
            log_fatal "passwords.json не прошёл валидацию"
        fi
    fi

    if ! is_disk_space_ok / 200; then
        log_fatal "Недостаточно места на /, нужно >= 200 МБ"
    fi

    # Auto-detect 1С user if not specified
    if [[ -z "$SRV_USER" ]]; then
        local detected
        detected=$(get_1c_user)
        if [[ "$detected" == "unknown" ]]; then
            log_fatal "Не удалось автоматически определить пользователя 1С. Укажите --user"
        fi
        SRV_USER="$detected"
        log_info "Auto-detected 1С user: $SRV_USER"
    fi

    log_info "Preflight checks passed"
}

# =============================================================================
# Stage orchestration
# =============================================================================

# shellcheck disable=SC2317  # stage funcs reachable in production; stubs return via log_fatal+exit
run_stages() {
    log_section "Этап 1 — Системные зависимости и CA"
    prereq_run

    log_section "Этап 2 — Установка CryptoPro"
    cryptopro_install_run "$DISTRIB_PATH"

    log_section "Этап 3 — Проверка лицензии"
    license_check || true   # license_check returns non-zero on warnings, that's OK

    if (( ! SKIP_KEYS )); then
        log_section "Этап 5 — Импорт ключевых контейнеров"
        keys_import_run "$KEYS_DIR" "$SRV_USER"
    else
        log_warn "Этап 5 пропущен (--skip-keys)"
    fi

    if (( ! SKIP_CERTS )); then
        log_section "Этап 6 — Импорт сертификатов"
        certs_import_run "$CERTS_DIR" "$SRV_USER"
    else
        log_warn "Этап 6 пропущен (--skip-certs)"
    fi

    if (( ! SKIP_PASSWORDS )); then
        log_section "Этап 7 — Установка паролей"
        passwords_run "$PASSWORDS_FILE" "$SRV_USER"
    else
        log_warn "Этап 7 пропущен (--skip-passwords)"
    fi

    log_section "Этап 8 — Финальные тесты"
    tests_run "$SRV_USER" "$PASSWORDS_FILE"

    log_section "Этап 9 — Рестарт службы 1С"
    restart_1c_service
}

# =============================================================================
# 1С service restart with admin choice
# =============================================================================

restart_1c_service() {
    if (( ${LOG_DRY_RUN:-0} )); then
        log_dry "restart 1С service"
        return 0
    fi

    if (( NO_RESTART )); then
        log_warn "Рестарт пропущен (--no-restart)"
        log_summary "1С service restart" "SKIPPED — рестартуйте вручную"
        return 0
    fi

    if ! is_1c_service_active; then
        log_warn "Служба 1С не активна, рестарт не требуется"
        log_summary "1С service restart" "NOT NEEDED"
        return 0
    fi

    local unit
    if [[ -n "$SERVICE_NAME" ]]; then
        unit="$SERVICE_NAME"
    else
        unit=$(get_1c_service_unit)
        [[ "$unit" == "unknown" ]] && \
            log_fatal "Не удалось определить 1С-юнит. Укажите --service-name"
    fi
    log_info "Целевой 1С-юнит: $unit"

    if (( ! FORCE_RESTART )); then
        log_warn "Перезапуск службы 1С прервёт работу пользователей."
        log_warn "Текущее время: $(date '+%Y-%m-%d %H:%M %Z')"
        local proc_count
        proc_count=$(pgrep -c '^(ragent|rmngr|rphost)$' 2>/dev/null || echo 0)
        log_warn "Активных процессов 1С: $proc_count"

        if [[ ! -t 0 ]]; then
            log_fatal "Подтверждение требуется, но stdin не TTY. Используйте --force-restart или --no-restart"
        fi

        local confirm
        read -r -p "Перезапустить службу 1С сейчас? [y/N]: " confirm
        if [[ "$confirm" != "y" && "$confirm" != "Y" ]]; then
            log_warn "Рестарт пропущен пользователем"
            log_summary "1С service restart" "SKIPPED — пользователь отказался"
            return 0
        fi
    fi

    log_cmd "Restarting 1С service: $unit" systemctl restart "$unit"
    sleep 60
    local proc_count
    proc_count=$(pgrep -c '^(ragent|rmngr|rphost)$' 2>/dev/null || echo 0)
    log_info "1С service restarted, processes: $proc_count"
    log_summary "1С service restart" "OK ($proc_count processes)"
}

# =============================================================================
# Traps
# =============================================================================

# shellcheck disable=SC2317  # called via trap ERR
on_error() {
    local exit_code=$?
    local line_no=$1
    log_error "Скрипт упал на строке $line_no, exit=$exit_code"
    log_error "См. ${LOG_ERR_FILE:-/tmp/cryptopro-deploy-fallback.log}"
    [[ -n "${BACKUP_DIR:-}" ]] && log_error "Бэкапы: $BACKUP_DIR"
    [[ -n "${DEPLOY_ID:-}" ]] && log_error "Для отката (v0.3+): install.sh --rollback $DEPLOY_ID"
    cleanup_secrets || true
}

# =============================================================================
# Main
# =============================================================================

main() {
    local start_time start_iso
    start_time=$(date +%s)
    start_iso=$(date '+%Y-%m-%d %H:%M:%S %z')

    parse_args "$@"

    # Handle rollback as separate flow
    if [[ "$MODE" == "rollback" ]]; then
        printf 'ERROR: --rollback will be implemented in v0.3\n' >&2
        printf 'Current deploy-id requested: %s\n' "$ROLLBACK_ID" >&2
        exit 2
    fi

    # Initialize fundamentals
    log_init
    LOG_DRY_RUN=$([[ "$MODE" == "dry-run" ]] && echo 1 || echo 0)

    trap 'on_error $LINENO' ERR
    trap 'cleanup_secrets || true' EXIT

    backup_init
    secrets_init

    log_info "============================================================"
    log_info "CryptoPro 1С Auto-Deploy $(print_version)"
    log_info "Mode: $MODE"
    log_info "Deploy ID: $DEPLOY_ID"
    log_info "============================================================"

    preflight_checks
    run_stages

    # shellcheck disable=SC2317  # reachable in prod; shellcheck thinks run_stages aborts via log_fatal stubs
    log_section "Отчёт"
    # shellcheck disable=SC2317
    report_generate "$start_time" "$start_iso" "$SKIP_KEYS" "$SKIP_CERTS" "$SKIP_PASSWORDS"

    # shellcheck disable=SC2317
    log_info "Готово."
    # shellcheck disable=SC2317
    log_info "Лог:    $LOG_RUN_FILE"
    # shellcheck disable=SC2317
    log_info "Отчёт:  $LOG_SUMMARY"
    # shellcheck disable=SC2317
    log_info "Бэкапы: $BACKUP_DIR"
}

main "$@"
