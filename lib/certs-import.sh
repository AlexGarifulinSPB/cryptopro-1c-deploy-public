#!/usr/bin/env bash
# =============================================================================
# lib/certs-import.sh — Stage 6: Import .cer certificates into uMy store
# =============================================================================
# Tasks:
#   1. Validate certs_dir (exists, has .cer files)
#   2. Backup pre-state: certmgr -list -store uMy (what was there before)
#   3. For each .cer file:
#        sudo -u <srv_user> certmgr -inst -file <cer> -store uMy
#      certmgr automatically links .cer to a key container if their public
#      keys match (CryptoPro magic — no -container option needed).
#   4. Verify final state: count "Ссылка на ключ : Есть" lines.
#      If any cert ended up unlinked → warn (means client provided cer
#      without matching container, or container not yet imported).
# =============================================================================

[[ "${_LOGGER_LOADED:-}"   != "1" ]] && { echo "FATAL: needs logger" >&2; exit 1; }
[[ "${_DETECTORS_LOADED:-}" != "1" ]] && { echo "FATAL: needs detectors" >&2; exit 1; }
[[ "${_BACKUP_LOADED:-}"   != "1" ]] && { echo "FATAL: needs backup" >&2; exit 1; }

readonly _CERTS_IMPORT_LOADED=1

# Path to certmgr (overridable for testing)
: "${CERTMGR_BIN:=/opt/cprocsp/bin/amd64/certmgr}"

# -----------------------------------------------------------------------------
# certs_import_run <certs_dir> <srv_user>
# -----------------------------------------------------------------------------
certs_import_run() {
    local certs_dir="$1"
    local srv_user="$2"

    if [[ -z "$certs_dir" ]] || [[ -z "$srv_user" ]]; then
        log_fatal "certs_import_run: certs_dir и srv_user обязательны"
    fi

    _certs_import_validate "$certs_dir"

    if (( ${LOG_DRY_RUN:-0} == 0 )); then
        backup_command_output "certmgr uMy store before certs-import" \
            sudo -u "$srv_user" "$CERTMGR_BIN" -list -store uMy || true
    fi

    _certs_import_install "$certs_dir" "$srv_user"

    if (( ${LOG_DRY_RUN:-0} )); then
        log_summary "Stage 6 (certs) planned" "would import from $certs_dir"
        return 0
    fi

    _certs_import_verify "$srv_user"
}

# -----------------------------------------------------------------------------
# Internal: validate certs_dir.
# -----------------------------------------------------------------------------
_certs_import_validate() {
    local certs_dir="$1"

    if [[ ! -d "$certs_dir" ]]; then
        log_fatal "Каталог сертификатов не существует: $certs_dir"
    fi

    local cer_count
    cer_count=$(find "$certs_dir" -maxdepth 1 -type f -iname '*.cer' | wc -l)

    if (( cer_count == 0 )); then
        log_fatal "В $certs_dir нет .cer-файлов"
    fi

    log_info "Найдено .cer-файлов: $cer_count"
}

# -----------------------------------------------------------------------------
# Internal: install each .cer via certmgr.
# -----------------------------------------------------------------------------
_certs_import_install() {
    local certs_dir="$1"
    local srv_user="$2"

    if (( ${LOG_DRY_RUN:-0} )); then
        local f
        while IFS= read -r f; do
            log_dry "certmgr -inst -file $f -store uMy (as $srv_user)"
        done < <(find "$certs_dir" -maxdepth 1 -type f -iname '*.cer')
        return 0
    fi

    if [[ ! -x "$CERTMGR_BIN" ]]; then
        log_fatal "certmgr недоступен ($CERTMGR_BIN) — CryptoPro установлен корректно?"
    fi

    local installed=0 failed=0
    local cer
    while IFS= read -r cer; do
        local basename
        basename=$(basename "$cer")
        log_info "Установка сертификата: $basename"

        # certmgr writes its messages on stdout/stderr; we capture and log
        if log_cmd "certmgr -inst $basename" \
            sudo -u "$srv_user" "$CERTMGR_BIN" \
                -inst -file "$cer" -store uMy; then
            installed=$((installed + 1))
        else
            failed=$((failed + 1))
            log_warn "Не удалось установить $basename — продолжаем с остальными"
        fi
    done < <(find "$certs_dir" -maxdepth 1 -type f -iname '*.cer')

    log_info "Установлено сертификатов: $installed (ошибок: $failed)"
    log_summary "Certs installed" "$installed"
    if (( failed > 0 )); then
        log_summary "Certs install failures" "$failed"
    fi
}

# -----------------------------------------------------------------------------
# Internal: verify that certificates ended up linked to containers.
# Looks at output of `certmgr -list -store uMy` and counts:
#   "Ссылка на ключ : Есть" — cert is linked to a container (success)
#   "Ссылка на ключ : Нет"  — cert is NOT linked (cer without matching container)
# -----------------------------------------------------------------------------
_certs_import_verify() {
    local srv_user="$1"

    log_info "Проверка привязки сертификатов к контейнерам..."

    if [[ ! -x "$CERTMGR_BIN" ]]; then
        log_warn "certmgr недоступен — пропуск финальной проверки"
        return 0
    fi

    local list_output
    list_output=$(sudo -u "$srv_user" "$CERTMGR_BIN" -list -store uMy 2>/dev/null || true)

    local linked unlinked
    linked=$(grep -c 'Ссылка на ключ\s*:\s*Есть' <<<"$list_output" || true)
    unlinked=$(grep -c 'Ссылка на ключ\s*:\s*Нет' <<<"$list_output" || true)

    log_info "Привязано к контейнерам: $linked"
    log_summary "Certs linked to keys" "$linked"

    if (( unlinked > 0 )); then
        log_warn "Сертификатов без привязки к ключу: $unlinked"
        log_warn "Возможно, клиент прислал .cer без соответствующего контейнера"
        log_summary "Certs UNLINKED" "$unlinked (manual fix needed)"
    fi

    log_summary "Stage 6 (certs)" "OK ($linked linked, $unlinked unlinked)"
}
