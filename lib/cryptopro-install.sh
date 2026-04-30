#!/usr/bin/env bash
# =============================================================================
# lib/cryptopro-install.sh — Stage 2: Install CryptoPro CSP packages
# =============================================================================
# Tasks:
#   1. Idempotency check: if both is_cryptopro_installed and is_cades_installed,
#      skip the entire stage with a log message.
#   2. Backup current dpkg state for cprocsp packages
#   3. Extract distrib (linux-amd64_deb.tgz) to /tmp/cprocsp_install/
#   4. dpkg -i mandatory packages (CRYPTOPRO_REQUIRED_PKGS)
#   5. dpkg -i cprocsp-pki-cades-64 (CRITICAL for ЭДО — prevents e5505925)
#   6. apt-get install -f -y to resolve any missing deps
#   7. Verify: csptest -enum -info shows 11 GOST algorithms
#
# After install, CryptoPro auto-activates demo licenses (90 days) via
# the cprocsp-pki-cades-64 postinst script. We DO NOT log license serials
# but we DO log the activation event for visibility.
# =============================================================================

[[ "${_LOGGER_LOADED:-}"   != "1" ]] && { echo "FATAL: needs logger" >&2; exit 1; }
[[ "${_DETECTORS_LOADED:-}" != "1" ]] && { echo "FATAL: needs detectors" >&2; exit 1; }
[[ "${_BACKUP_LOADED:-}"   != "1" ]] && { echo "FATAL: needs backup" >&2; exit 1; }

readonly _CRYPTOPRO_INSTALL_LOADED=1

# Where we extract the tgz. Mounted on disk, not tmpfs — distrib is ~38 MB
# and after extraction ~150 MB; tmpfs is too small on some hosts.
readonly CRYPTOPRO_EXTRACT_DIR="/tmp/cprocsp_install"
readonly CRYPTOPRO_EXTRACTED_SUBDIR="linux-amd64_deb"

# -----------------------------------------------------------------------------
# cryptopro_install_run <distrib_path>
#   Stage 2: extract and install CryptoPro packages.
# -----------------------------------------------------------------------------
cryptopro_install_run() {
    local distrib="$1"

    if [[ -z "$distrib" ]]; then
        log_fatal "cryptopro_install_run: --distrib не задан"
    fi
    if [[ ! -f "$distrib" ]]; then
        log_fatal "Дистрибутив не найден: $distrib"
    fi

    # Idempotency check
    if is_cryptopro_installed && is_cades_installed; then
        local ver
        ver=$(get_cryptopro_version)
        log_info "CryptoPro уже установлен (версия $ver, cades тоже на месте), пропуск этапа"
        log_summary "Stage 2 (cryptopro)" "уже установлен, версия $ver"
        return 0
    fi

    log_info "CryptoPro не установлен (или установлен частично) — продолжаем"

    # Backup current state
    if (( ${LOG_DRY_RUN:-0} == 0 )); then
        backup_command_output "cprocsp packages before install" \
            bash -c 'dpkg -l 2>/dev/null | grep cprocsp || echo "no cprocsp packages installed"' || true
    fi

    _cryptopro_extract "$distrib"
    _cryptopro_dpkg_install
    _cryptopro_verify
}

# -----------------------------------------------------------------------------
# Internal: extract the tgz to CRYPTOPRO_EXTRACT_DIR.
# -----------------------------------------------------------------------------
_cryptopro_extract() {
    local distrib="$1"

    log_info "Распаковка дистрибутива: $distrib"

    if (( ${LOG_DRY_RUN:-0} )); then
        log_dry "rm -rf $CRYPTOPRO_EXTRACT_DIR"
        log_dry "mkdir -p $CRYPTOPRO_EXTRACT_DIR"
        log_dry "tar xzf $distrib -C $CRYPTOPRO_EXTRACT_DIR"
        return 0
    fi

    rm -rf "$CRYPTOPRO_EXTRACT_DIR" || \
        log_fatal "Не удалось очистить $CRYPTOPRO_EXTRACT_DIR"
    mkdir -p "$CRYPTOPRO_EXTRACT_DIR" || \
        log_fatal "Не удалось создать $CRYPTOPRO_EXTRACT_DIR"

    log_cmd "tar xzf <distrib>" tar xzf "$distrib" -C "$CRYPTOPRO_EXTRACT_DIR"

    local extracted_dir="${CRYPTOPRO_EXTRACT_DIR}/${CRYPTOPRO_EXTRACTED_SUBDIR}"
    if [[ ! -d "$extracted_dir" ]]; then
        log_fatal "После распаковки нет каталога $extracted_dir — возможно, дистрибутив не linux-amd64_deb"
    fi

    local deb_count
    deb_count=$(find "$extracted_dir" -maxdepth 1 -name '*.deb' | wc -l)
    if (( deb_count < 6 )); then
        log_fatal "В $extracted_dir найдено только $deb_count .deb-файлов (ожидается 6+)"
    fi

    log_info "Распаковано: $deb_count .deb-файлов в $extracted_dir"
}

# -----------------------------------------------------------------------------
# Internal: dpkg -i required packages, then cades, then apt-get install -f.
# -----------------------------------------------------------------------------
_cryptopro_dpkg_install() {
    local extracted_dir="${CRYPTOPRO_EXTRACT_DIR}/${CRYPTOPRO_EXTRACTED_SUBDIR}"

    if (( ${LOG_DRY_RUN:-0} )); then
        log_dry "dpkg -i for required CryptoPro packages: ${CRYPTOPRO_REQUIRED_PKGS[*]}"
        log_dry "dpkg -i cprocsp-pki-cades-64 (CRITICAL for ЭДО)"
        log_dry "apt-get install -f -y (resolve missing deps)"
        log_summary "Stage 2 (cryptopro) planned" "would install ${#CRYPTOPRO_REQUIRED_PKGS[@]} required + cades"
        return 0
    fi

    # Required packages — collect actual file paths
    log_info "Установка обязательных пакетов CryptoPro..."
    local required_files=()
    local pkg
    for pkg in "${CRYPTOPRO_REQUIRED_PKGS[@]}"; do
        # Distribution names files like: lsb-cprocsp-base_5.0.13003-7_all.deb
        local file
        file=$(find "$extracted_dir" -maxdepth 1 -name "${pkg}_*.deb" -print -quit)
        if [[ -z "$file" ]]; then
            log_fatal "Не найден .deb для пакета $pkg в $extracted_dir"
        fi
        required_files+=("$file")
    done

    # Single dpkg -i call for all required packages — handles inter-package
    # dependencies that wouldn't resolve if installed one-by-one
    log_cmd "dpkg -i ${CRYPTOPRO_REQUIRED_PKGS[*]}" dpkg -i "${required_files[@]}"

    # cades-64 — separate call because it has different version (2.0.x not 5.0.x)
    log_info "Установка cprocsp-pki-cades-64 (КРИТИЧНО для ЭДО)..."
    local cades_file
    cades_file=$(find "$extracted_dir" -maxdepth 1 -name 'cprocsp-pki-cades-64_*.deb' -print -quit)
    if [[ -z "$cades_file" ]]; then
        log_fatal "Не найден cprocsp-pki-cades-64_*.deb в $extracted_dir"
    fi
    log_cmd "dpkg -i cprocsp-pki-cades-64" dpkg -i "$cades_file"

    # Resolve any missing dependencies — best-effort, don't fail on this
    log_info "Доустановка зависимостей (apt-get install -f)..."
    log_cmd "apt-get install -f -y" \
        env DEBIAN_FRONTEND=noninteractive apt-get install -f -y -qq || \
        log_warn "apt-get install -f завершился с ошибкой, продолжаем (не критично, если verify проходит)"
}

# -----------------------------------------------------------------------------
# Internal: verify the install.
#   Checks: is_cryptopro_installed, is_cades_installed, csptest -enum -info.
# -----------------------------------------------------------------------------
_cryptopro_verify() {
    if (( ${LOG_DRY_RUN:-0} )); then
        # Nothing to verify in dry-run — nothing was installed
        return 0
    fi

    log_info "Проверка установки..."

    if ! is_cryptopro_installed; then
        log_fatal "После установки is_cryptopro_installed = false"
    fi
    if ! is_cades_installed; then
        log_fatal "После установки is_cades_installed = false (нет cprocsp-pki-cades-64)"
    fi

    local ver
    ver=$(get_cryptopro_version)
    log_info "CryptoPro версия: $ver"

    # csptest -enum -info should report "11 items found" (GOST algorithms)
    if [[ -x /opt/cprocsp/bin/amd64/csptest ]]; then
        local algos_line
        algos_line=$(/opt/cprocsp/bin/amd64/csptest -enum -info 2>/dev/null | grep -E '[0-9]+ items found' || true)
        if [[ -n "$algos_line" ]]; then
            log_info "csptest -enum -info: $algos_line"
            local count
            count=$(grep -oE '[0-9]+' <<<"$algos_line" | head -1)
            if [[ "$count" != "11" ]]; then
                log_warn "Ожидалось 11 ГОСТ-алгоритмов, обнаружено: $count"
            fi
        else
            log_warn "csptest -enum -info не вернул '11 items found'"
        fi
    else
        log_warn "/opt/cprocsp/bin/amd64/csptest отсутствует или не исполняемый"
    fi

    log_summary "Stage 2 (cryptopro)" "OK, версия $ver"
}
