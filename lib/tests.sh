#!/usr/bin/env bash
# =============================================================================
# lib/tests.sh — Stage 8: Final verification tests
# =============================================================================
# Read-only checks that confirm the deployment actually works.
# All tests are non-destructive (no system changes), so dry-run still
# performs the checks (just like license_check does).
#
# Tests:
#   1. csptest -enum -info → 11 GOST algorithms (CryptoPro health)
#   2. csptest -keyset -enum_containers (as srv_user) → N containers (≥1)
#   3. certmgr -list -store uMy (as srv_user) → N certs, M linked
#   4. (Optional) cryptcp -signf round-trip — only if container has no
#      password set or password is supplied (not yet — v0.2)
#
# Failures are recorded as warnings (log_error) but DO NOT fatal-exit.
# Stage 9 (report_generate) needs to run even after partial test failures.
# =============================================================================

[[ "${_LOGGER_LOADED:-}"   != "1" ]] && { echo "FATAL: needs logger" >&2; exit 1; }
[[ "${_DETECTORS_LOADED:-}" != "1" ]] && { echo "FATAL: needs detectors" >&2; exit 1; }

readonly _TESTS_LOADED=1

# Overridable for tests
: "${CSPTEST_BIN:=/opt/cprocsp/bin/amd64/csptest}"
: "${CERTMGR_BIN:=/opt/cprocsp/bin/amd64/certmgr}"
# In production: runs CryptoPro tools as srv_user via sudo.
# In unit tests: set TESTS_AS_USER='' to skip sudo and run as the test user.
# Note: := triggers on null OR unset; we use = which triggers only on unset
# so an explicit empty value (TESTS_AS_USER='') is preserved.
: "${TESTS_AS_USER=sudo}"

# Expected number of GOST algorithms reported by `csptest -enum -info`
readonly TESTS_EXPECTED_ALGOS=11

# -----------------------------------------------------------------------------
# tests_run <srv_user> [<passwords_file>]
#   srv_user — user account that runs 1С (e.g. usr1cv8)
#   passwords_file — optional, reserved for v0.2 cryptcp signing test
# -----------------------------------------------------------------------------
tests_run() {
    local srv_user="$1"
    # shellcheck disable=SC2034  # reserved for v0.2 signing test
    local pwfile="${2:-}"

    if [[ -z "$srv_user" ]]; then
        log_fatal "tests_run: srv_user обязателен"
    fi

    log_info "Запуск финальных проверок..."

    local fails=0

    _tests_csptest_algos      || fails=$((fails + 1))
    _tests_containers_visible "$srv_user" || fails=$((fails + 1))
    _tests_certs_visible      "$srv_user" || fails=$((fails + 1))

    if (( fails == 0 )); then
        log_info "Все финальные проверки пройдены"
        log_summary "Stage 8 (tests)" "OK (3/3 проверок пройдены)"
    else
        log_warn "Финальные проверки: $fails из 3 не пройдены — см. errors.log"
        log_summary "Stage 8 (tests)" "WARN ($fails/3 проверок не пройдены)"
    fi

    return 0
}

# -----------------------------------------------------------------------------
# Internal: csptest -enum -info shows 11 GOST algorithms.
# Returns 0 on success, 1 on any deviation.
# -----------------------------------------------------------------------------
_tests_csptest_algos() {
    log_info "Тест 1/3: csptest -enum -info (ГОСТ-алгоритмы)..."

    if [[ ! -x "$CSPTEST_BIN" ]]; then
        log_error "csptest недоступен ($CSPTEST_BIN)"
        return 1
    fi

    local algos_line count
    algos_line=$("$CSPTEST_BIN" -enum -info 2>/dev/null | grep -E '[0-9]+ items found' || true)

    if [[ -z "$algos_line" ]]; then
        log_error "csptest -enum -info не вернул '<N> items found'"
        return 1
    fi

    count=$(grep -oE '[0-9]+' <<<"$algos_line" | head -1)

    log_info "  csptest сообщает: $algos_line"
    log_summary "GOST algorithms" "$count"

    if [[ "$count" != "$TESTS_EXPECTED_ALGOS" ]]; then
        log_warn "  Ожидалось $TESTS_EXPECTED_ALGOS алгоритмов, обнаружено $count"
        return 1
    fi

    log_info "  OK: $count алгоритмов как ожидалось"
    return 0
}

# -----------------------------------------------------------------------------
# Internal: enumerate containers visible to srv_user. Need at least 1.
# Returns 0 if at least 1 container, 1 otherwise.
# -----------------------------------------------------------------------------
_tests_containers_visible() {
    local srv_user="$1"

    log_info "Тест 2/3: csptest -enum_containers (для $srv_user)..."

    if [[ ! -x "$CSPTEST_BIN" ]]; then
        log_error "csptest недоступен ($CSPTEST_BIN)"
        return 1
    fi

    local count
    if [[ -n "$TESTS_AS_USER" ]]; then
        count=$($TESTS_AS_USER -u "$srv_user" "$CSPTEST_BIN" \
            -keyset -enum_containers -fqcn -verifycontext 2>/dev/null \
            | grep -cF 'HDIMAGE' || true)
    else
        count=$("$CSPTEST_BIN" \
            -keyset -enum_containers -fqcn -verifycontext 2>/dev/null \
            | grep -cF 'HDIMAGE' || true)
    fi
    count="${count:-0}"

    log_info "  Контейнеров обнаружено: $count"
    log_summary "Containers visible" "$count"

    if (( count == 0 )); then
        log_warn "  Контейнеров не обнаружено — 1С не сможет подписывать"
        return 1
    fi

    log_info "  OK: $count контейнер(ов) видны для $srv_user"
    return 0
}

# -----------------------------------------------------------------------------
# Internal: enumerate certificates in uMy store. Report linked vs unlinked.
# Returns 0 if the store can be queried (no count requirement), 1 on tool errors.
# -----------------------------------------------------------------------------
_tests_certs_visible() {
    local srv_user="$1"

    log_info "Тест 3/3: certmgr -list -store uMy (для $srv_user)..."

    if [[ ! -x "$CERTMGR_BIN" ]]; then
        log_error "certmgr недоступен ($CERTMGR_BIN)"
        return 1
    fi

    local list_output
    if [[ -n "$TESTS_AS_USER" ]]; then
        list_output=$($TESTS_AS_USER -u "$srv_user" "$CERTMGR_BIN" \
            -list -store uMy 2>/dev/null || true)
    else
        list_output=$("$CERTMGR_BIN" -list -store uMy 2>/dev/null || true)
    fi

    if [[ -z "$list_output" ]]; then
        log_warn "  certmgr -list ничего не вернул (хранилище пусто или ошибка)"
        log_summary "Certs in uMy store" "0"
        # Empty cert store is unusual but not necessarily fatal — admin may
        # have skipped certs intentionally with --skip-certs
        return 0
    fi

    local linked unlinked total
    linked=$(grep -c 'Ссылка на ключ\s*:\s*Есть' <<<"$list_output" || true)
    unlinked=$(grep -c 'Ссылка на ключ\s*:\s*Нет' <<<"$list_output" || true)
    linked="${linked:-0}"
    unlinked="${unlinked:-0}"
    total=$((linked + unlinked))

    log_info "  Сертификатов в uMy: $total (привязано к ключам: $linked, без привязки: $unlinked)"
    log_summary "Certs in uMy store" "$total ($linked linked, $unlinked unlinked)"

    if (( unlinked > 0 )); then
        log_warn "  $unlinked сертификат(ов) без привязки — клиент дал .cer без контейнера?"
    fi

    log_info "  OK: certmgr успешно опросил хранилище"
    return 0
}
