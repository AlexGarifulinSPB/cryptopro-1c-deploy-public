#!/usr/bin/env bash
# =============================================================================
# lib/prereq.sh — Stage 1: System prerequisites
# =============================================================================
# Tasks:
#   1. apt update (refresh package lists)
#   2. apt install -y PREREQ_APT_PKGS (libpcsclite1, pcscd, opensc-pkcs11,
#      libccid, libeac3, jq)
#   3. update-ca-certificates --fresh (CRITICAL: prevents 1С 9db1fa37 errors)
#
# Idempotent: yes
#   - apt install on already-installed pkgs is a no-op
#   - update-ca-certificates --fresh is safe to re-run
#   - We additionally short-circuit on update-ca-certificates if hash symlinks
#     already exceed threshold (faster on repeated runs)
#
# Backup before changes:
#   - dpkg -l (what was installed before)
#   - count of CA hash symlinks (to detect changes)
# =============================================================================

[[ "${_LOGGER_LOADED:-}" != "1" ]] && { echo "FATAL: needs logger" >&2; exit 1; }
[[ "${_DETECTORS_LOADED:-}" != "1" ]] && { echo "FATAL: needs detectors" >&2; exit 1; }
[[ "${_BACKUP_LOADED:-}" != "1" ]] && { echo "FATAL: needs backup" >&2; exit 1; }

readonly _PREREQ_LOADED=1

# Apt packages needed for CryptoPro and our agent itself (jq for passwords.json)
readonly PREREQ_APT_PKGS=(
    libpcsclite1
    pcscd
    opensc-pkcs11
    libccid
    libeac3
    jq
)

# -----------------------------------------------------------------------------
# prereq_run
#   Stage 1: install apt deps + refresh CA certs.
#   Returns 0 on success, fatal on hard errors.
# -----------------------------------------------------------------------------
prereq_run() {
    _prereq_apt_install
    _prereq_ca_certs_refresh
    log_summary "Stage 1 (prereq)" "OK"
}

# -----------------------------------------------------------------------------
# Internal: install apt packages, skipping already-installed ones.
# -----------------------------------------------------------------------------
_prereq_apt_install() {
    log_info "Проверка apt-зависимостей..."

    # Determine which packages are missing
    local missing=()
    local pkg
    for pkg in "${PREREQ_APT_PKGS[@]}"; do
        if is_pkg_installed "$pkg"; then
            log_debug "  $pkg: already installed"
        else
            missing+=("$pkg")
        fi
    done

    if (( ${#missing[@]} == 0 )); then
        log_info "Все apt-пакеты уже установлены, пропуск"
        log_summary "  apt deps" "уже установлены"
        return 0
    fi

    log_info "Будут установлены: ${missing[*]}"

    # Backup pre-state (only when we'll actually modify something)
    if (( ${LOG_DRY_RUN:-0} == 0 )); then
        # shellcheck disable=SC2016  # ${binary:Package} is dpkg-query format, NOT a bash var
        backup_command_output "pkgs before prereq apt install" \
            dpkg-query -W -f='${binary:Package}\t${Status}\n' || true
    fi

    # apt update — needed once before install for fresh systems
    log_cmd "apt update" apt-get update -qq

    # apt install — non-interactive
    log_cmd "apt install: ${missing[*]}" \
        env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "${missing[@]}"

    # In dry-run, nothing was actually installed — skip verification
    if (( ${LOG_DRY_RUN:-0} )); then
        log_summary "  apt deps planned" "${missing[*]}"
        return 0
    fi

    # Verify post-install
    local still_missing=()
    for pkg in "${missing[@]}"; do
        is_pkg_installed "$pkg" || still_missing+=("$pkg")
    done
    if (( ${#still_missing[@]} > 0 )); then
        log_fatal "После apt install отсутствуют: ${still_missing[*]}"
    fi

    log_info "Установлено пакетов: ${#missing[@]}"
    log_summary "  apt deps installed" "${missing[*]}"
}

# -----------------------------------------------------------------------------
# Internal: refresh CA certificates (critical for 1С TLS).
# Short-circuits if certificates already look good (idempotent fast path).
# -----------------------------------------------------------------------------
_prereq_ca_certs_refresh() {
    log_info "Проверка CA-сертификатов..."

    local count_before
    count_before=$(get_ca_certs_count)
    log_debug "CA hash symlinks before: $count_before"

    if is_ca_certs_ok; then
        log_info "CA-сертификаты уже в порядке (хеш-симлинков: $count_before), пропуск --fresh"
        log_summary "  CA certs" "OK ($count_before symlinks, no refresh needed)"
        return 0
    fi

    log_warn "Мало CA-симлинков ($count_before), запуск update-ca-certificates --fresh"
    log_warn "Это критично для устранения ошибки 1С 9db1fa37 (TLS-ветка)"

    # Backup pre-state
    if (( ${LOG_DRY_RUN:-0} == 0 )); then
        backup_command_output "ca-certs symlinks before refresh" \
            bash -c 'ls -la /etc/ssl/certs/ 2>&1' || true
    fi

    # The actual refresh
    log_cmd "update-ca-certificates --fresh" update-ca-certificates --fresh

    # In dry-run, nothing was actually changed — skip verification
    if (( ${LOG_DRY_RUN:-0} )); then
        log_summary "  CA certs planned" "would refresh ($count_before symlinks before)"
        return 0
    fi

    # Verify post-state
    local count_after
    count_after=$(get_ca_certs_count)
    log_info "CA hash symlinks after: $count_after"

    if ! is_ca_certs_ok; then
        log_fatal "После update-ca-certificates --fresh симлинков всё ещё мало: $count_after"
    fi

    log_summary "  CA certs" "refreshed: $count_before → $count_after symlinks"
}
