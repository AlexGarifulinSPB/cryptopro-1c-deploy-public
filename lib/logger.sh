#!/usr/bin/env bash
# =============================================================================
# lib/logger.sh — Logging facility
# =============================================================================
# Provides:
#   - log_init: initialize log directory and files
#   - log_info / log_warn / log_error / log_fatal / log_debug / log_dry
#   - log_section: stage separators
#   - log_summary: structured key=value output for summary.txt
#   - log_cmd: log + execute + log result
#   - log_secret_op: log password operations without leaking secrets
#   - short_hash: fingerprint helper
#
# Globals (set by log_init):
#   LOG_DIR, LOG_RUN_FILE, LOG_ERR_FILE, LOG_SUMMARY, DEPLOY_ID
#
# Set externally:
#   LOG_DRY_RUN (0 or 1) — set by install.sh after parsing args
#   DEBUG (0 or 1) — env variable, controls log_debug
#   NO_COLOR (any) — disables ANSI colors
#
# Status: contract defined, implementation TODO in v0.1
# =============================================================================

# shellcheck disable=SC2034  # vars are referenced from other modules

readonly _LOGGER_LOADED=1

# -----------------------------------------------------------------------------
# Color codes (ANSI). Set to empty if NO_COLOR or non-TTY.
# -----------------------------------------------------------------------------
if [[ -t 1 ]] && [[ -z "${NO_COLOR:-}" ]]; then
    readonly _C_RESET=$'\033[0m'
    readonly _C_YELLOW=$'\033[33m'
    readonly _C_RED=$'\033[31m'
    readonly _C_BOLD_RED=$'\033[1;31m'
    readonly _C_CYAN=$'\033[36m'
    readonly _C_DIM=$'\033[2m'
else
    readonly _C_RESET=""
    readonly _C_YELLOW=""
    readonly _C_RED=""
    readonly _C_BOLD_RED=""
    readonly _C_CYAN=""
    readonly _C_DIM=""
fi

# -----------------------------------------------------------------------------
# log_init
#   Create LOG_DIR (/var/log/cryptopro-1c-deploy/<deploy-id>/) and initialize
#   run.log, errors.log, summary.txt as empty files.
#   Sets DEPLOY_ID, LOG_DIR, LOG_RUN_FILE, LOG_ERR_FILE, LOG_SUMMARY.
#
#   Idempotent within a single process run.
#   Must be called once from install.sh BEFORE any other log_* function.
#   Exits with code 1 if /var/log is not writable (this happens before set -e).
# -----------------------------------------------------------------------------
log_init() {
    DEPLOY_ID="$(date +%Y-%m-%d_%H-%M-%S)"
    LOG_DIR="/var/log/cryptopro-1c-deploy/${DEPLOY_ID}"

    # Bail out early if we can't write to /var/log
    if ! mkdir -p "$LOG_DIR" 2>/dev/null; then
        echo "FATAL: Cannot create log directory: $LOG_DIR" >&2
        echo "FATAL: Check /var/log permissions and run as root" >&2
        exit 1
    fi
    chmod 750 "$LOG_DIR"

    LOG_RUN_FILE="${LOG_DIR}/run.log"
    LOG_ERR_FILE="${LOG_DIR}/errors.log"
    LOG_SUMMARY="${LOG_DIR}/summary.txt"

    : >"$LOG_RUN_FILE"
    : >"$LOG_ERR_FILE"
    : >"$LOG_SUMMARY"
    chmod 640 "$LOG_RUN_FILE" "$LOG_ERR_FILE" "$LOG_SUMMARY"

    LOG_DRY_RUN="${LOG_DRY_RUN:-0}"
}

# -----------------------------------------------------------------------------
# Internal: timestamp prefix for log files
# -----------------------------------------------------------------------------
_log_ts() {
    date '+%Y-%m-%d %H:%M:%S'
}

# -----------------------------------------------------------------------------
# Internal: write a log line to run.log AND optionally to a second file (errors.log)
# Args: <level_5_chars> <message> [<extra_file>]
# -----------------------------------------------------------------------------
_log_write() {
    local level="$1"
    local msg="$2"
    local extra_file="${3:-}"
    local line
    line="$(_log_ts) [${level}] ${msg}"

    if [[ -n "${LOG_RUN_FILE:-}" ]]; then
        printf '%s\n' "$line" >>"$LOG_RUN_FILE" 2>/dev/null || true
    fi
    if [[ -n "$extra_file" ]] && [[ -n "${!extra_file:-}" ]]; then
        printf '%s\n' "$line" >>"${!extra_file}" 2>/dev/null || true
    fi
}

# -----------------------------------------------------------------------------
# log_info "<message>"
#   Info-level message. Goes to run.log + stdout (no color).
# -----------------------------------------------------------------------------
log_info() {
    local msg="$*"
    _log_write "INFO " "$msg"
    printf '%s\n' "$msg"
}

# -----------------------------------------------------------------------------
# log_warn "<message>"
#   Warning. run.log + stdout (yellow).
# -----------------------------------------------------------------------------
log_warn() {
    local msg="$*"
    _log_write "WARN " "$msg"
    printf '%s%s%s\n' "$_C_YELLOW" "$msg" "$_C_RESET"
}

# -----------------------------------------------------------------------------
# log_error "<message>"
#   Error. run.log + errors.log + stderr (red). Does NOT exit.
# -----------------------------------------------------------------------------
log_error() {
    local msg="$*"
    _log_write "ERROR" "$msg" LOG_ERR_FILE
    printf '%s%s%s\n' "$_C_RED" "$msg" "$_C_RESET" >&2
}

# -----------------------------------------------------------------------------
# log_fatal "<message>"
#   Fatal error. Same as log_error + exit 1.
# -----------------------------------------------------------------------------
log_fatal() {
    local msg="$*"
    _log_write "FATAL" "$msg" LOG_ERR_FILE
    printf '%s%s%s\n' "$_C_BOLD_RED" "$msg" "$_C_RESET" >&2
    exit 1
}

# -----------------------------------------------------------------------------
# log_debug "<message>"
#   Debug message. Only written if DEBUG=1.
# -----------------------------------------------------------------------------
log_debug() {
    [[ "${DEBUG:-0}" != "1" ]] && return 0
    local msg="$*"
    _log_write "DEBUG" "$msg"
    printf '%s[debug] %s%s\n' "$_C_DIM" "$msg" "$_C_RESET"
}

# -----------------------------------------------------------------------------
# log_dry "<message>"
#   Dry-run "would do" message. run.log + stdout (cyan).
# -----------------------------------------------------------------------------
log_dry() {
    local msg="$*"
    _log_write "DRY  " "would do: $msg"
    printf '%s[DRY-RUN] would do: %s%s\n' "$_C_CYAN" "$msg" "$_C_RESET"
}

# -----------------------------------------------------------------------------
# log_section "<title>"
#   Print a stage separator with title in stdout, run.log, AND summary.txt.
# -----------------------------------------------------------------------------
log_section() {
    local title="$*"
    local sep="================================================================"
    printf '\n%s\n== %s\n%s\n' "$sep" "$title" "$sep"
    {
        printf '\n%s\n== %s\n%s\n' "$sep" "$title" "$sep"
    } >>"$LOG_RUN_FILE" 2>/dev/null || true
    {
        printf '\n=== %s ===\n' "$title"
    } >>"$LOG_SUMMARY" 2>/dev/null || true
}

# -----------------------------------------------------------------------------
# log_summary "<key>" "<value>"
#   Append a key/value line to summary.txt.
#   Format: "  Key                   : value" (two-space indent, padded to ~22 chars)
# -----------------------------------------------------------------------------
log_summary() {
    local key="$1"
    local value="$2"
    printf '  %-22s: %s\n' "$key" "$value" >>"$LOG_SUMMARY" 2>/dev/null || true
}

# -----------------------------------------------------------------------------
# log_cmd "<description>" cmd arg1 arg2 ...
#   Log description, execute command, log result code.
#   In --dry-run: only logs "would do", returns 0.
#   Returns the command's exit code.
#
#   IMPORTANT: NEVER pass passwords or license keys as arguments to log_cmd.
#   They will appear in run.log. Use log_secret_op + raw command for those.
# -----------------------------------------------------------------------------
log_cmd() {
    local description="$1"
    shift
    if (( ${LOG_DRY_RUN:-0} )); then
        log_dry "${description}: $*"
        return 0
    fi
    log_debug "exec: $*"
    log_info "$description"
    "$@" >>"$LOG_RUN_FILE" 2>&1
    local rc=$?
    if (( rc != 0 )); then
        log_error "Command failed (rc=$rc): $*"
    fi
    return $rc
}

# -----------------------------------------------------------------------------
# log_secret_op "<description>" "<object>" "<fingerprint>"
#   Log an operation involving a secret. Writes "<description> on '<object>' (sha256: <fp>)"
#   Does NOT accept the secret itself. Use short_hash() to derive fingerprint.
#
#   Example:
#     log_secret_op "Setting password" "$container_name" "$(short_hash "$pwd")"
# -----------------------------------------------------------------------------
log_secret_op() {
    local description="$1"
    local object="$2"
    local fp="$3"
    log_info "${description} on '${object}' (sha256: ${fp})"
}

# -----------------------------------------------------------------------------
# short_hash "<string>"
#   Print the first 8 hex chars of SHA-256 hash of input.
#   For debug fingerprints — not cryptographically meaningful.
# -----------------------------------------------------------------------------
short_hash() {
    printf '%s' "$1" | sha256sum | cut -c1-8
}
