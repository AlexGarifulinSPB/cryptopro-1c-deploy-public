#!/usr/bin/env bash
# =============================================================================
# lib/license.sh — Stage 3: License check (NOT install)
# =============================================================================
# Per ADR-006: agent does NOT install license keys. CryptoPro auto-activates
# Trial 90 days on package install (via cprocsp-pki-cades-64 postinst, which
# applies two demo licenses for CSP and CAdES). Commercial key install is
# manually performed by admin after Trial expires:
#
#   sudo /opt/cprocsp/sbin/amd64/cpconfig -license -set "<KEY>"
#
# This module only CHECKS license status and reports.
#
# Output of `cpconfig -license -view` (verified on <your-host>, 2026-04-29):
#   License validity:
#   <serial>
#   Expires: 94 day(s)
#   License type: Demo.
#
# Note: serial number is NEVER logged — security policy (ADR-001).
# =============================================================================

[[ "${_LOGGER_LOADED:-}"   != "1" ]] && { echo "FATAL: needs logger" >&2; exit 1; }
[[ "${_DETECTORS_LOADED:-}" != "1" ]] && { echo "FATAL: needs detectors" >&2; exit 1; }

readonly _LICENSE_LOADED=1

# Thresholds for warning/error/fatal classification (in days)
readonly LICENSE_WARN_THRESHOLD=30   # < 30 days → warn
readonly LICENSE_ERROR_THRESHOLD=7   # < 7 days → error in summary

# Path to cpconfig binary (overridable for testing).
# Set as a normal var (not readonly) so test harness can override.
: "${CPCONFIG_BIN:=/opt/cprocsp/sbin/amd64/cpconfig}"

# -----------------------------------------------------------------------------
# license_check
#   Run cpconfig -license -view, parse output, fill log_summary.
#   Returns:
#     0 — active, > LICENSE_WARN_THRESHOLD days remaining (OK)
#     1 — active, LICENSE_ERROR_THRESHOLD <= days <= LICENSE_WARN_THRESHOLD (warn)
#     2 — active, days < LICENSE_ERROR_THRESHOLD (error in summary, not fatal)
#     fatal — expired or no license at all (we can't proceed without crypto ops)
# -----------------------------------------------------------------------------
license_check() {
    # cpconfig -license -view is a read-only operation (no system changes),
    # so we run it in dry-run too — this lets users see the actual license
    # status before deciding whether to --apply.

    log_info "Проверка лицензии CryptoPro..."

    if [[ ! -x "$CPCONFIG_BIN" ]]; then
        log_fatal "cpconfig не найден или не исполняемый ($CPCONFIG_BIN) — CryptoPro установлен корректно?"
    fi

    local days lic_type
    days=$(get_license_expire_days)
    lic_type=$(get_license_type)

    if [[ -z "$days" ]] || [[ -z "$lic_type" ]]; then
        log_fatal "Не удалось распарсить вывод cpconfig -license -view"
    fi

    log_info "Тип лицензии: $lic_type"
    log_info "Осталось дней: $days"
    log_summary "License type" "$lic_type"
    log_summary "License days remaining" "$days"

    # In dry-run, report status but don't fail or affect exit code —
    # status classification is informational only.
    if (( ${LOG_DRY_RUN:-0} )); then
        if (( days <= 0 )); then
            log_warn "[DRY-RUN] Лицензия истекла — при --apply будет fatal"
            log_summary "License status" "EXPIRED ($days days) — would fail --apply"
        elif (( days < LICENSE_ERROR_THRESHOLD )); then
            log_warn "[DRY-RUN] Лицензия истекает менее чем через $LICENSE_ERROR_THRESHOLD дней"
            log_summary "License status" "ERROR — истекает через $days дней"
        elif (( days < LICENSE_WARN_THRESHOLD )); then
            log_warn "[DRY-RUN] Лицензия истекает менее чем через $LICENSE_WARN_THRESHOLD дней"
            log_summary "License status" "WARN — истекает через $days дней"
        else
            log_summary "License status" "OK ($days дней до истечения)"
        fi
        return 0
    fi

    # Real-run classification (with non-zero return codes)
    if (( days <= 0 )); then
        log_fatal "Лицензия истекла (осталось $days дней). Установите коммерческий ключ: sudo /opt/cprocsp/sbin/amd64/cpconfig -license -set \"<KEY>\""
    fi

    if (( days < LICENSE_ERROR_THRESHOLD )); then
        log_error "Лицензия истекает менее чем через $LICENSE_ERROR_THRESHOLD дней (осталось $days)!"
        log_error "СРОЧНО установите коммерческий ключ через cpconfig -license -set"
        log_summary "License status" "ERROR — истекает через $days дней"
        return 2
    fi

    if (( days < LICENSE_WARN_THRESHOLD )); then
        log_warn "Лицензия истекает менее чем через $LICENSE_WARN_THRESHOLD дней (осталось $days)"
        log_warn "Рекомендуем установить коммерческий ключ заранее"
        log_summary "License status" "WARN — истекает через $days дней"
        return 1
    fi

    log_info "Лицензия в порядке (осталось $days дней)"
    log_summary "License status" "OK ($days дней до истечения)"
    return 0
}
