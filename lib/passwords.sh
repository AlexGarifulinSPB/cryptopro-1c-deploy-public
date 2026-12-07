#!/usr/bin/env bash
# =============================================================================
# lib/passwords.sh — Stage 7: Detect container password state, instruct admin
# =============================================================================
# DESIGN NOTE — why this module does NOT call csptest -passwd -change:
#
# In CryptoPro 5.0 R3, `csptest -passwd -change <PIN>` (with or without an
# old `-passwd <OLD>`) HANGS in non-interactive contexts:
#   - Without -passwd: process spins at 99.9% CPU forever
#   - With -passwd:    process silently sleeps, never returns
#   - Both ignore SIGINT/SIGTERM; only SIGKILL stops them
# A SIGKILL'd csptest may leave the container in an inconsistent state.
#
# Since password change CANNOT be safely automated with csptest in this
# version, this module uses a "detect-and-instruct" strategy:
#   1. Enumerate containers (csptest -enum_containers, read-only, fast)
#   2. For each: probe state via -pininfo (read-only, fast)
#   3. Compare desired (from passwords.json) vs actual state
#   4. Emit precise per-container instructions to summary.txt for the admin
#      to run interactively in a TTY session.
#
# Passwords from passwords.json are NEVER logged (security policy ADR-001).
# We only log container FQCNs, current state, and the *fact* that a password
# was provided in the json (not its value).
# =============================================================================

[[ "${_LOGGER_LOADED:-}"   != "1" ]] && { echo "FATAL: passwords.sh needs logger.sh" >&2; exit 1; }
[[ "${_SECRETS_LOADED:-}"  != "1" ]] && { echo "FATAL: passwords.sh needs secrets.sh" >&2; exit 1; }

readonly _PASSWORDS_LOADED=1

# Overridable for tests
: "${CSPTEST_BIN:=/opt/cprocsp/bin/amd64/csptest}"
# How to run csptest as srv_user. Set to "sudo" in production. Tests can
# override with `: "${PASSWORDS_AS_USER=}"` (empty string) to call csptest
# directly as the test user. Note `=` (not `:=`) preserves an explicit empty
# value passed from the environment.
: "${PASSWORDS_AS_USER=sudo}"

# -----------------------------------------------------------------------------
# Public: passwords_run <passwords.json | ""> <srv_user>
#
# When passwords_file is empty string, runs in pure-detection mode: probes
# every container's pin state and writes a generic instruction block.
# When passwords_file is provided, additionally compares against desired
# state from json and emits per-container guidance.
#
# Always returns 0 on success — this stage does not block deployment.
# Returns non-zero only on hard infrastructure failure (csptest missing,
# bad srv_user, can't enumerate containers).
# -----------------------------------------------------------------------------
passwords_run() {
    local passwords_file="$1"
    local srv_user="$2"

    if [[ -z "$srv_user" ]]; then
        log_fatal "passwords_run: srv_user обязателен"
    fi

    if [[ ! -x "$CSPTEST_BIN" ]]; then
        log_fatal "passwords_run: csptest не найден: $CSPTEST_BIN"
    fi

    log_info "Этап 7 — Анализ паролей контейнеров (detect-and-instruct)"

    # Step 1: enumerate containers
    local containers_raw
    if ! containers_raw=$(_passwords_enum_containers "$srv_user"); then
        log_warn "Не удалось получить список контейнеров — этап пропущен"
        log_summary "Stage 7 (passwords)" "SKIPPED — нет доступа к csptest -enum_containers"
        return 0
    fi

    if [[ -z "$containers_raw" ]]; then
        log_info "Контейнеров не обнаружено для пользователя $srv_user"
        log_summary "Stage 7 (passwords)" "SKIPPED — контейнеров нет"
        return 0
    fi

    local container_count
    container_count=$(printf '%s\n' "$containers_raw" | wc -l)
    log_info "Обнаружено контейнеров: $container_count"

    # Step 2: read desired password names from json (without exposing values)
    local -a desired_names=()
    if [[ -n "$passwords_file" && -f "$passwords_file" ]]; then
        if ! validate_passwords_file "$passwords_file" 2>/dev/null; then
            log_warn "passwords.json не прошёл валидацию — переход в pure-detect режим"
            passwords_file=""
        else
            mapfile -t desired_names < <(_passwords_list_names_from_json "$passwords_file")
            log_info "passwords.json содержит записей: ${#desired_names[@]}"
        fi
    fi

    # Step 3: probe each container's pin state, classify, write instructions
    local instr_block
    instr_block=$(mktemp)
    {
        printf '\n=== Этап 7 — Установка паролей (требует ручного TTY) ===\n'
        printf '\n'
        printf '%s\n' "ВАЖНО: csptest -passwd НЕ работает non-interactively"
        printf '%s\n' "       в CryptoPro 5.0 R3 — виснет, требует SIGKILL."
        printf '%s\n' "       Команды ниже выполняйте В ЖИВОМ ТЕРМИНАЛЕ под root,"
        printf '%s\n' "       НЕ через cron/скрипт/CI."
        printf '\n'
    } >"$instr_block"

    local has_password=0 no_password=0 unknown=0 total=0
    while IFS= read -r fqcn; do
        [[ -z "$fqcn" ]] && continue
        total=$(( total + 1 ))

        local state
        state=$(_passwords_probe "$fqcn" "$srv_user")

        case "$state" in
            HAS_PASSWORD)
                has_password=$(( has_password + 1 ))
                _passwords_emit_instruction "$fqcn" "HAS_PASSWORD" "${desired_names[@]:-}" >>"$instr_block"
                ;;
            NO_PASSWORD)
                no_password=$(( no_password + 1 ))
                _passwords_emit_instruction "$fqcn" "NO_PASSWORD" "${desired_names[@]:-}" >>"$instr_block"
                ;;
            *)
                unknown=$(( unknown + 1 ))
                _passwords_emit_instruction "$fqcn" "UNKNOWN" "${desired_names[@]:-}" >>"$instr_block"
                ;;
        esac
    done < <(printf '%s\n' "$containers_raw")

    # Step 4: append shared verification footer
    {
        printf '\n'
        printf '%s\n' "Проверка после установки пароля (read-only, безопасно):"
        printf '  sudo -u %s %s \\\n' "$srv_user" "$CSPTEST_BIN"
        printf '    %s\n' "-passwd -container '<FQCN>' -pininfo"
        printf '\n'
    } >>"$instr_block"

    # Step 5: append the entire block to summary
    if [[ -n "${LOG_SUMMARY:-}" && -f "$LOG_SUMMARY" ]]; then
        cat "$instr_block" >>"$LOG_SUMMARY"
    fi
    rm -f "$instr_block"

    log_info "Состояние: $no_password без пароля, $has_password с паролем, $unknown неизв."
    log_summary "Stage 7 (passwords)" "DETECT: $no_password без / $has_password с / $unknown неизв. (см. ниже)"

    return 0
}

# -----------------------------------------------------------------------------
# Internal: run csptest as srv_user. Wraps the sudo invocation so tests can
# override PASSWORDS_AS_USER="" to skip sudo entirely.
# -----------------------------------------------------------------------------
_passwords_run_csptest() {
    local srv_user="$1"
    shift
    if [[ -n "${PASSWORDS_AS_USER:-}" ]]; then
        # shellcheck disable=SC2086
        ${PASSWORDS_AS_USER} -u "$srv_user" "$CSPTEST_BIN" "$@"
    else
        "$CSPTEST_BIN" "$@"
    fi
}

# -----------------------------------------------------------------------------
# Internal: enumerate FQCNs of all containers for srv_user.
# Output: one FQCN per line. Empty output if no containers.
# Returns 1 on csptest failure.
# -----------------------------------------------------------------------------
_passwords_enum_containers() {
    local srv_user="$1"
    local raw rc

    # csptest -keyset -enum_containers -fqcn writes FQCNs after a banner line.
    # Lines starting with \\.\HDIMAGE\ or \\.\REGISTRY\ are containers.
    raw=$(_passwords_run_csptest "$srv_user" \
            -keyset -enum_containers -fqcn -verifycontext 2>&1)
    rc=$?
    if (( rc != 0 )); then
        log_warn "csptest -enum_containers вернул код $rc"
        return 1
    fi

    # Filter only container path lines.
    # Real csptest output starts FQCNs with: \\.\HDIMAGE\... or \\.\REGISTRY\...
    # That's TWO backslashes, then dot, then backslash, then store type.
    # In grep -E: each literal backslash is \\, dot is \., so:
    #   \\\\        — match \\ (two backslashes)
    #   \.          — match literal .
    #   \\          — match one backslash
    printf '%s\n' "$raw" | grep -E '^\\\\\.\\(HDIMAGE|REGISTRY|FAT12_)' || true
}

# -----------------------------------------------------------------------------
# Internal: probe one container's pin state.
# Echoes one of: HAS_PASSWORD | NO_PASSWORD | UNKNOWN
# Uses csptest -passwd -pininfo (read-only, completes in <1s).
# -----------------------------------------------------------------------------
_passwords_probe() {
    local fqcn="$1"
    local srv_user="$2"
    local out

    out=$(_passwords_run_csptest "$srv_user" -passwd -container "$fqcn" -pininfo 2>&1) || true

    if [[ "$out" == *"No password needed"* ]]; then
        printf 'NO_PASSWORD\n'
    elif [[ "$out" == *"Passwd needed"* ]]; then
        printf 'HAS_PASSWORD\n'
    else
        printf 'UNKNOWN\n'
    fi
}

# -----------------------------------------------------------------------------
# Internal: extract container names (keys) from passwords.json.
# Output: one container name per line. Does NOT extract the password values.
# -----------------------------------------------------------------------------
_passwords_list_names_from_json() {
    local file="$1"
    if command -v jq >/dev/null 2>&1; then
        jq -r '.containers[]?.name // empty' "$file" 2>/dev/null
    else
        # Best-effort fallback if jq missing — extract "name" fields
        grep -oE '"name"[[:space:]]*:[[:space:]]*"[^"]*"' "$file" \
            | sed -E 's/.*"([^"]*)"$/\1/'
    fi
}

# -----------------------------------------------------------------------------
# Internal: emit per-container instruction block to stdout.
# Args: fqcn state [desired_names...]
# -----------------------------------------------------------------------------
_passwords_emit_instruction() {
    local fqcn="$1"
    local state="$2"
    shift 2
    local -a desired_names=("$@")

    local in_json=0
    local n
    for n in "${desired_names[@]}"; do
        if [[ "$n" == "$fqcn" ]]; then
            in_json=1
            break
        fi
    done

    printf '%s\n' "----------------------------------------------------------------"
    printf '%s\n' "Контейнер: $fqcn"

    case "$state" in
        NO_PASSWORD)
            printf '%s\n' "  Текущее состояние: БЕЗ ПАРОЛЯ"
            if (( in_json )); then
                printf '%s\n' "  Действие: установить пароль из passwords.json"
                printf '%s\n' "  Команда (новый пароль из json):"
                printf '    sudo -u <user> %s \\\n' "$CSPTEST_BIN"
                printf '      -passwd -container '\''%s'\'' \\\n' "$fqcn"
                printf '      -change '\''<NEW_PASSWORD_FROM_JSON>'\''\n'
            else
                printf '%s\n' "  Действие: пароль не требуется (нет в passwords.json)"
            fi
            ;;
        HAS_PASSWORD)
            printf '%s\n' "  Текущее состояние: ПАРОЛЬ УСТАНОВЛЕН"
            if (( in_json )); then
                printf '%s\n' "  Действие: проверьте, актуален ли пароль из passwords.json"
                printf '%s\n' "  Если нужно сменить (требует знания старого пароля):"
                printf '    sudo -u <user> %s \\\n' "$CSPTEST_BIN"
                printf '      -passwd -container '\''%s'\'' \\\n' "$fqcn"
                printf '      -change '\''<NEW_PASSWORD>'\'' -passwd '\''<OLD_PASSWORD>'\''\n'
            else
                printf '%s\n' "  Действие: пароль установлен ранее, актуальность не проверяется"
            fi
            ;;
        UNKNOWN)
            printf '%s\n' "  Текущее состояние: НЕ ОПРЕДЕЛЕНО (csptest -pininfo вернул неожиданный вывод)"
            printf '%s\n' "  Действие: проверьте контейнер вручную:"
            printf '    sudo -u <user> %s \\\n' "$CSPTEST_BIN"
            printf '      -passwd -container '\''%s'\'' -pininfo\n' "$fqcn"
            ;;
    esac
}
