#!/usr/bin/env bash
# =============================================================================
# lib/backup.sh — Backup facility
# =============================================================================
# Provides:
#   - backup_init: create backup directory and manifest
#   - backup_path: copy a file/dir into backup, register in manifest
#   - backup_command_output: save stdout+stderr of a command
#   - backup_list: human-readable manifest dump (used by rollback in v0.3)
#   - backup_restore: restore a path from backup (v0.3)
#
# Globals (set by backup_init):
#   BACKUP_DIR        — /root/cryptopro_backups/<deploy-id>/
#   BACKUP_MANIFEST   — ${BACKUP_DIR}/manifest.json
#
# Manifest format (one entry per line, JSON Lines):
#   {"timestamp":"...","kind":"path","src":"...","dst":"...","reason":"...","sha256":"..."}
#   {"timestamp":"...","kind":"command","cmd":"...","dst":"...","reason":"...","exit_code":N}
#
# Choice of JSONL over single JSON: append-only, crash-safe, easy to parse.
#
# NEVER backed up (security policy):
#   - passwords.json (lives on engineer's machine, not on server)
#   - /run/cryptopro-1c-deploy/* (temp password files; live <1s)
#   - License keys (v2.0+ when license install is added)
# =============================================================================

[[ "${_LOGGER_LOADED:-}" != "1" ]] && {
    echo "FATAL: backup.sh requires logger.sh to be sourced first" >&2
    exit 1
}

readonly _BACKUP_LOADED=1

# -----------------------------------------------------------------------------
# backup_init
#   Create BACKUP_DIR with chmod 700 and write empty manifest.json.
#   In --dry-run: log "would create" and skip.
#   Sets BACKUP_DIR, BACKUP_MANIFEST.
#   Idempotent: if BACKUP_DIR already exists, just verifies permissions.
# -----------------------------------------------------------------------------
backup_init() {
    : "${DEPLOY_ID:?backup_init requires DEPLOY_ID set by log_init}"
    BACKUP_DIR="/root/cryptopro_backups/${DEPLOY_ID}"
    BACKUP_MANIFEST="${BACKUP_DIR}/manifest.json"

    if (( ${LOG_DRY_RUN:-0} )); then
        log_dry "create backup directory: $BACKUP_DIR (chmod 700)"
        return 0
    fi

    if ! mkdir -p "$BACKUP_DIR" 2>/dev/null; then
        log_fatal "Не удалось создать каталог бэкапов: $BACKUP_DIR"
    fi
    chmod 700 "$BACKUP_DIR" || log_fatal "chmod 700 на $BACKUP_DIR не удался"

    # Initialize manifest if not exists (idempotent)
    if [[ ! -f "$BACKUP_MANIFEST" ]]; then
        : >"$BACKUP_MANIFEST"
        chmod 600 "$BACKUP_MANIFEST"
    fi

    log_debug "backup_init: BACKUP_DIR=$BACKUP_DIR"
    log_summary "Backup dir" "$BACKUP_DIR"
}

# -----------------------------------------------------------------------------
# Internal: append a JSON line to the manifest.
# Args: <json_object_as_string>
# -----------------------------------------------------------------------------
_backup_manifest_append() {
    local json="$1"
    [[ -n "${BACKUP_MANIFEST:-}" ]] || return 0
    [[ -f "$BACKUP_MANIFEST" ]] || return 0
    printf '%s\n' "$json" >>"$BACKUP_MANIFEST"
}

# -----------------------------------------------------------------------------
# Internal: produce ISO-8601 timestamp with timezone, e.g. 2026-04-29T18:45:12+00:00
# -----------------------------------------------------------------------------
_backup_ts() {
    date -u '+%Y-%m-%dT%H:%M:%S+00:00'
}

# -----------------------------------------------------------------------------
# backup_path "<source_path>" "<reason>"
#   Copy source_path into BACKUP_DIR with hashed name, append entry to manifest.
#   Behavior:
#     - source missing → log_warn, return 1 (NOT fatal — caller decides)
#     - source is file → cp -p (preserve timestamps/permissions)
#     - source is dir  → tar czf (preserve owner/permissions in archive)
#   The destination filename uses a short hash of the source path for uniqueness:
#     /root/cryptopro_backups/<deploy_id>/<hash>_<basename>[.tar.gz]
#   In --dry-run: log "would backup", return 0.
# -----------------------------------------------------------------------------
backup_path() {
    local src="$1"
    local reason="$2"

    if (( ${LOG_DRY_RUN:-0} )); then
        log_dry "backup '$src' (reason: $reason)"
        return 0
    fi

    if [[ ! -e "$src" ]]; then
        log_warn "backup_path: источник не существует, пропуск: $src"
        return 1
    fi

    : "${BACKUP_DIR:?backup_init must be called first}"

    local hash basename dst
    hash=$(short_hash "$src")
    basename=$(basename "$src")

    if [[ -d "$src" ]]; then
        dst="${BACKUP_DIR}/${hash}_${basename}.tar.gz"
        log_debug "backup_path (dir): $src -> $dst"
        if ! tar czf "$dst" -C "$(dirname "$src")" "$basename" 2>>"$LOG_RUN_FILE"; then
            log_error "backup_path: tar failed for $src"
            return 1
        fi
    else
        dst="${BACKUP_DIR}/${hash}_${basename}"
        log_debug "backup_path (file): $src -> $dst"
        if ! cp -p "$src" "$dst" 2>>"$LOG_RUN_FILE"; then
            log_error "backup_path: cp failed for $src"
            return 1
        fi
    fi
    chmod 600 "$dst" 2>/dev/null || true

    # Compute sha256 of the saved artifact (for integrity verification on restore)
    local sha
    sha=$(sha256sum "$dst" 2>/dev/null | awk '{print $1}')

    # JSON-escape the reason and src/dst (basic — no quotes/backslashes expected here)
    local json
    json=$(printf '{"timestamp":"%s","kind":"path","src":"%s","dst":"%s","reason":"%s","sha256":"%s"}' \
        "$(_backup_ts)" "${src//\"/\\\"}" "${dst//\"/\\\"}" "${reason//\"/\\\"}" "$sha")
    _backup_manifest_append "$json"

    log_info "Backed up: $src -> $(basename "$dst")"
    return 0
}

# -----------------------------------------------------------------------------
# backup_command_output "<reason>" cmd arg1 arg2 ...
#   Run command, save its stdout+stderr to BACKUP_DIR/cmd_<N>_<hash>.txt,
#   register in manifest with the actual exit code.
#   In --dry-run: log "would capture", return 0.
#   IMPORTANT: do NOT pass passwords / license keys as arguments — they will
#   be saved verbatim. Use this only for diagnostic commands like dpkg -l.
# -----------------------------------------------------------------------------
backup_command_output() {
    local reason="$1"
    shift

    if (( ${LOG_DRY_RUN:-0} )); then
        log_dry "capture output of '$*' (reason: $reason)"
        return 0
    fi

    : "${BACKUP_DIR:?backup_init must be called first}"

    # Stable counter via manifest line count
    local n
    n=$(wc -l <"$BACKUP_MANIFEST" 2>/dev/null || echo 0)
    n=$((n + 1))

    local hash dst
    hash=$(short_hash "$*")
    dst="${BACKUP_DIR}/cmd_$(printf '%03d' "$n")_${hash}.txt"

    log_debug "backup_command: $* -> $dst"

    # Run the command with combined stdout+stderr captured
    "$@" >"$dst" 2>&1
    local rc=$?
    chmod 600 "$dst" 2>/dev/null || true

    local json
    json=$(printf '{"timestamp":"%s","kind":"command","cmd":"%s","dst":"%s","reason":"%s","exit_code":%d}' \
        "$(_backup_ts)" "${*//\"/\\\"}" "${dst//\"/\\\"}" "${reason//\"/\\\"}" "$rc")
    _backup_manifest_append "$json"

    if (( rc != 0 )); then
        log_warn "backup_command_output: '$*' exited $rc (output saved anyway)"
    fi
    return $rc
}

# -----------------------------------------------------------------------------
# backup_list
#   Print manifest in human-readable form (used by --rollback in v0.3).
# -----------------------------------------------------------------------------
backup_list() {
    : "${BACKUP_MANIFEST:?backup_init must be called first}"
    if [[ ! -s "$BACKUP_MANIFEST" ]]; then
        log_info "Бэкапов в манифесте нет"
        return 0
    fi
    if command -v jq >/dev/null 2>&1; then
        jq -r '"\(.timestamp) [\(.kind)] \(.src // .cmd) -> \(.dst) (\(.reason))"' \
            <"$BACKUP_MANIFEST"
    else
        # Fallback if jq is unavailable for some reason
        cat "$BACKUP_MANIFEST"
    fi
}

# -----------------------------------------------------------------------------
# backup_restore "<source_path>"
#   Restore the given source_path from this backup.
#   Used internally by rollback.sh (v0.3).
# -----------------------------------------------------------------------------
backup_restore() {
    log_fatal "TODO(v0.3): backup_restore — used by rollback"
}
