#!/usr/bin/env bash
# =============================================================================
# lib/secrets.sh — Safe handling of passwords for CryptoPro containers
# =============================================================================
# Provides:
#   - secrets_init: create secure tmpfs directory under /run
#   - secret_to_tmpfile: write password to a chmod 600 file in /run
#   - cleanup_secrets: shred and remove all temp password files (idempotent)
#   - validate_passwords_file: check passwords.json schema and permissions
#   - read_password: extract password for a specific container via jq
#
# Globals (set by secrets_init):
#   SECRETS_DIR — /run/cryptopro-1c-deploy/<deploy-id>/
#
# Why /run? — it's tmpfs (RAM-backed), files there:
#   - never hit disk
#   - never end up in swap (CONFIG_SWAP excludes tmpfs)
#   - vanish on reboot
#   - can be wiped via shred for paranoia
#
# Design (per Notion VM facts Round 2):
#   csptest 5.0 R3 has NO stdin/file option for -change <PIN>.
#   Password must be passed as command-line argument. Temp files in /run serve
#   as a buffer between validation (in install.sh preflight) and use (in
#   passwords.sh::apply_password). Password is visible in `ps aux` only during
#   the ~ms while csptest runs. This is acceptable risk — see ADR-001.
# =============================================================================

[[ "${_LOGGER_LOADED:-}" != "1" ]] && {
    echo "FATAL: secrets.sh requires logger.sh to be sourced first" >&2
    exit 1
}

readonly _SECRETS_LOADED=1

# Maximum supported passwords.json schema version (we accept exactly this)
readonly PASSWORDS_SCHEMA_VERSION=1

# -----------------------------------------------------------------------------
# secrets_init
#   Create /run/cryptopro-1c-deploy/<deploy-id>/ with chmod 700.
#   Called once from install.sh. The trap EXIT for cleanup is registered
#   in install.sh main() (not here, to keep traps centralized).
# -----------------------------------------------------------------------------
secrets_init() {
    : "${DEPLOY_ID:?secrets_init requires DEPLOY_ID set by log_init}"
    SECRETS_DIR="/run/cryptopro-1c-deploy/${DEPLOY_ID}"

    if (( ${LOG_DRY_RUN:-0} )); then
        log_dry "create secrets dir: $SECRETS_DIR (chmod 700, on tmpfs)"
        return 0
    fi

    # Ensure /run exists (it always should on systemd hosts; sanity check)
    if [[ ! -d /run ]]; then
        log_fatal "/run не существует — секреты не могут быть размещены безопасно"
    fi

    if ! mkdir -p "$SECRETS_DIR" 2>/dev/null; then
        log_fatal "Не удалось создать каталог секретов: $SECRETS_DIR"
    fi
    chmod 700 "$SECRETS_DIR" || log_fatal "chmod 700 на $SECRETS_DIR не удался"

    # Verify /run is actually tmpfs (warn, don't fail — some exotic setups differ)
    local fstype
    fstype=$(stat -f -c '%T' "$SECRETS_DIR" 2>/dev/null || echo unknown)
    if [[ "$fstype" != "tmpfs" ]]; then
        log_warn "secrets_init: $SECRETS_DIR не на tmpfs (тип: $fstype). Пароли могут попасть на диск!"
    else
        log_debug "secrets_init: $SECRETS_DIR on tmpfs — OK"
    fi
}

# -----------------------------------------------------------------------------
# secret_to_tmpfile <password>
#   Print path to a chmod 600 file containing the password (no trailing newline).
#   File: ${SECRETS_DIR}/pwd_<random_hex>
#   Owner: root (current process). Caller is expected to run csptest as
#   another user via sudo -u; the file is readable to that user only if root
#   reads it and passes its content as an argument (which we do).
#
#   Caller pattern:
#     pwfile=$(secret_to_tmpfile "$pwd")
#     pwd_value=$(< "$pwfile")
#     csptest -passwd -change "$pwd_value" ...
#     unset pwd_value
#   The file remains in SECRETS_DIR until cleanup_secrets() is called via trap.
# -----------------------------------------------------------------------------
secret_to_tmpfile() {
    local pwd_value="$1"
    : "${SECRETS_DIR:?secrets_init must be called first}"

    if (( ${LOG_DRY_RUN:-0} )); then
        # Return a fake path — dry-run never reads it
        printf '%s/pwd_dryrun\n' "$SECRETS_DIR"
        return 0
    fi

    # 16 hex chars = 64 bits randomness — sufficient for collision avoidance
    local rand pwfile
    rand=$(head -c 8 /dev/urandom | od -An -tx1 | tr -d ' \n')
    pwfile="${SECRETS_DIR}/pwd_${rand}"

    # Atomic create + restrictive perms BEFORE writing
    ( umask 077 && : >"$pwfile" ) || {
        log_error "secret_to_tmpfile: не удалось создать $pwfile"
        return 1
    }

    # Write password without trailing newline
    printf '%s' "$pwd_value" >"$pwfile"

    printf '%s\n' "$pwfile"
}

# -----------------------------------------------------------------------------
# cleanup_secrets
#   Shred (-u) every regular file in SECRETS_DIR, then rm -rf the directory.
#   Idempotent and safe to call from trap EXIT, even if SECRETS_DIR was never
#   created (--dry-run, or early failure before secrets_init).
# -----------------------------------------------------------------------------
cleanup_secrets() {
    [[ -z "${SECRETS_DIR:-}" ]] && return 0
    [[ ! -d "$SECRETS_DIR" ]] && return 0

    if (( ${LOG_DRY_RUN:-0} )); then
        return 0
    fi

    # shred each regular file (best-effort — tmpfs files can't really be shredded
    # in the disk sense, but shred zero-fills which is good defense-in-depth)
    if command -v shred >/dev/null 2>&1; then
        find "$SECRETS_DIR" -type f -exec shred -u {} \; 2>/dev/null || true
    fi
    rm -rf "$SECRETS_DIR" 2>/dev/null || true

    # Best-effort log; logger may already be torn down at trap-time
    if [[ -n "${LOG_RUN_FILE:-}" ]] && [[ -f "$LOG_RUN_FILE" ]]; then
        printf '%s [INFO ] secrets cleaned up: %s\n' \
            "$(date '+%Y-%m-%d %H:%M:%S')" "$SECRETS_DIR" >>"$LOG_RUN_FILE" 2>/dev/null || true
    fi
}

# -----------------------------------------------------------------------------
# validate_passwords_file <path>
#   Validate passwords.json. Returns 0 if valid, 1 if not.
#   Checks (in order):
#     1. file exists and is readable
#     2. permissions are no broader than 0600
#     3. file is valid JSON (jq .)
#     4. has top-level "version" field equal to PASSWORDS_SCHEMA_VERSION
#     5. has top-level "containers" array
#     6. each container has non-empty "name" and "password"
#     7. no duplicate container names
#   On failure, logs a concrete error message via log_error.
# -----------------------------------------------------------------------------
validate_passwords_file() {
    local pwfile="$1"

    if (( ${LOG_DRY_RUN:-0} )); then
        # In dry-run we still want to validate, since this catches user mistakes
        # before they discover them post-install.
        :
    fi

    # 1. existence
    if [[ ! -e "$pwfile" ]]; then
        log_error "passwords.json не найден: $pwfile"
        return 1
    fi
    if [[ ! -r "$pwfile" ]]; then
        log_error "passwords.json не читается (проверьте права): $pwfile"
        return 1
    fi

    # 2. permissions <= 0600
    local mode
    mode=$(stat -c '%a' "$pwfile" 2>/dev/null)
    if [[ -z "$mode" ]]; then
        log_error "не удалось получить права файла: $pwfile"
        return 1
    fi
    # Right-pad to 4 digits for consistent comparison (e.g., "600" -> "0600")
    while (( ${#mode} < 4 )); do mode="0${mode}"; done
    # Allow 0400 and 0600. Anything else is too permissive.
    case "$mode" in
        0400|0600) ;;
        *)
            log_error "passwords.json имеет небезопасные права $mode (нужно 600): $pwfile"
            log_error "Исправь: chmod 600 $pwfile"
            return 1
            ;;
    esac

    # 3. valid JSON
    if ! command -v jq >/dev/null 2>&1; then
        log_error "jq не установлен — не могу валидировать passwords.json"
        log_error "Установи: sudo apt install -y jq"
        return 1
    fi
    if ! jq empty "$pwfile" 2>>"$LOG_ERR_FILE"; then
        log_error "passwords.json не валидный JSON: $pwfile"
        return 1
    fi

    # 4. version
    local version
    version=$(jq -r '.version // empty' "$pwfile")
    if [[ -z "$version" ]]; then
        log_error "passwords.json: отсутствует поле version"
        return 1
    fi
    if [[ "$version" != "$PASSWORDS_SCHEMA_VERSION" ]]; then
        log_error "passwords.json: неподдерживаемая version=$version (агент ожидает $PASSWORDS_SCHEMA_VERSION)"
        return 1
    fi

    # 5. containers array
    local has_containers
    has_containers=$(jq -r '.containers | type' "$pwfile" 2>/dev/null)
    if [[ "$has_containers" != "array" ]]; then
        log_error "passwords.json: поле containers должно быть массивом"
        return 1
    fi

    local count
    count=$(jq -r '.containers | length' "$pwfile")
    if (( count == 0 )); then
        log_warn "passwords.json: пустой список containers — нечего устанавливать"
        # Empty is allowed (user explicitly chose to skip)
    fi

    # 6. each container has name + password
    local bad
    bad=$(jq -r '
        .containers
        | to_entries[]
        | select(
            (.value.name // "") == ""
            or (.value.password // "") == ""
          )
        | "[\(.key)]: missing or empty name/password"
    ' "$pwfile")
    if [[ -n "$bad" ]]; then
        log_error "passwords.json: некоторые контейнеры некорректны:"
        while IFS= read -r line; do
            log_error "  $line"
        done <<<"$bad"
        return 1
    fi

    # 7. no duplicate names
    local dups
    dups=$(jq -r '
        .containers
        | map(.name)
        | group_by(.)
        | map(select(length > 1) | .[0])
        | .[]
    ' "$pwfile")
    if [[ -n "$dups" ]]; then
        log_error "passwords.json: дублирующиеся имена контейнеров:"
        while IFS= read -r dup; do
            log_error "  $dup"
        done <<<"$dups"
        return 1
    fi

    log_info "passwords.json валиден: $count контейнер(ов)"
    return 0
}

# -----------------------------------------------------------------------------
# read_password <passwords.json> <container_name>
#   Print the password for the given container.
#   Prints to stdout. NEVER logs the value (only fingerprint via log_debug).
#   Returns 1 if container not found in the file.
# -----------------------------------------------------------------------------
read_password() {
    local pwfile="$1"
    local container="$2"

    [[ -r "$pwfile" ]] || { log_error "read_password: $pwfile not readable"; return 1; }

    # --arg passes the value safely (no shell expansion, JSON-quoted)
    local pwd_value
    pwd_value=$(jq -r --arg name "$container" '
        .containers[] | select(.name == $name) | .password
    ' "$pwfile")

    if [[ -z "$pwd_value" || "$pwd_value" == "null" ]]; then
        log_error "read_password: контейнер не найден в passwords.json: $container"
        return 1
    fi

    log_debug "read_password: container=$(short_hash "$container") sha256=$(short_hash "$pwd_value")"
    printf '%s' "$pwd_value"
}
