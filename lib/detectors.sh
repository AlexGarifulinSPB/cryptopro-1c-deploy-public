#!/usr/bin/env bash
# =============================================================================
# lib/detectors.sh — Pure read-only system state detectors
# =============================================================================
# Principles:
#   - Pure functions: read system state, never modify
#   - Always return 0 (true) or 1 (false), never abort
#   - No dependencies between detectors
#   - Safe to call any number of times
#
# Function categories:
#   System:    is_root, is_supported_os, get_os_id, get_os_version,
#              is_pkg_installed, is_command_available
#   CryptoPro: is_cryptopro_installed, is_cades_installed, get_cryptopro_version,
#              is_license_active, get_license_expire_days, get_license_type,
#              does_container_exist, is_cert_bound, does_container_have_password
#   CA:        is_ca_certs_ok, get_ca_certs_count
#   1С:        is_user_1c_running, get_1c_user, is_1c_service_active,
#              get_1c_service_unit
#   FS:        path_readable, is_disk_space_ok
#
# Status: contract defined, partial implementation in v0.1
# =============================================================================

[[ "${_LOGGER_LOADED:-}" != "1" ]] && {
    echo "FATAL: detectors.sh requires logger.sh to be sourced first" >&2
    exit 1
}

readonly _DETECTORS_LOADED=1

# Mandatory CryptoPro packages (CRYPTOPRO_REQUIRED_PKGS)
# shellcheck disable=SC2034
readonly CRYPTOPRO_REQUIRED_PKGS=(
    lsb-cprocsp-base
    lsb-cprocsp-rdr-64
    lsb-cprocsp-kc1-64
    lsb-cprocsp-capilite-64
    lsb-cprocsp-ca-certs
    cprocsp-curl-64
)

# Supported OS combinations: id|version_id
readonly SUPPORTED_OS=(
    "ubuntu|22.04"
    "ubuntu|24.04"
    "debian|11"
    "debian|12"
)

# =============================================================================
# System
# =============================================================================

# is_root — return 0 if EUID == 0
is_root() { [[ "$EUID" -eq 0 ]]; }

# is_supported_os — check /etc/os-release against SUPPORTED_OS list
is_supported_os() {
    local id ver
    id=$(get_os_id)
    ver=$(get_os_version)
    local pair="${id}|${ver}"
    local entry
    for entry in "${SUPPORTED_OS[@]}"; do
        [[ "$entry" == "$pair" ]] && return 0
    done
    return 1
}

# get_os_id — print "ubuntu" / "debian" / "unknown"
get_os_id() {
    if [[ -r /etc/os-release ]]; then
        # shellcheck disable=SC1091
        ( . /etc/os-release && printf '%s' "${ID:-unknown}" )
    else
        printf 'unknown'
    fi
}

# get_os_version — print "22.04" / "11" / "unknown"
get_os_version() {
    if [[ -r /etc/os-release ]]; then
        # shellcheck disable=SC1091
        ( . /etc/os-release && printf '%s' "${VERSION_ID:-unknown}" )
    else
        printf 'unknown'
    fi
}

# is_pkg_installed <package> — check via dpkg-query
is_pkg_installed() {
    local pkg="$1"
    dpkg-query -W -f='${Status}' "$pkg" 2>/dev/null | grep -q '^install ok installed$'
}

# is_command_available <command>
is_command_available() {
    command -v "$1" >/dev/null 2>&1
}

# =============================================================================
# CryptoPro
# =============================================================================

# is_cryptopro_installed — all CRYPTOPRO_REQUIRED_PKGS installed
is_cryptopro_installed() {
    local pkg
    for pkg in "${CRYPTOPRO_REQUIRED_PKGS[@]}"; do
        is_pkg_installed "$pkg" || return 1
    done
    return 0
}

# is_cades_installed — cprocsp-pki-cades-64 installed (critical for ЭДО)
is_cades_installed() {
    is_pkg_installed cprocsp-pki-cades-64
}

# get_cryptopro_version — print "5.0.13003-7" or "none"
get_cryptopro_version() {
    if is_pkg_installed lsb-cprocsp-base; then
        dpkg-query -W -f='${Version}' lsb-cprocsp-base 2>/dev/null
    else
        printf 'none'
    fi
}

# is_license_active — license has positive remaining days
is_license_active() {
    local days
    days=$(get_license_expire_days)
    [[ -n "$days" ]] && (( days > 0 ))
}

# get_license_expire_days — print remaining days as integer, or empty if no license
# Output of `cpconfig -license -view`:
#   License validity:
#   <serial>
#   Expires: NN day(s)
#   License type: Demo.
get_license_expire_days() {
    local out
    out=$(/opt/cprocsp/sbin/amd64/cpconfig -license -view 2>/dev/null) || return 1
    grep -oP 'Expires:\s*\K\d+' <<<"$out" | head -1
}

# get_license_type — print "Demo" / "Standard" / "Expired" / empty
get_license_type() {
    local out
    out=$(/opt/cprocsp/sbin/amd64/cpconfig -license -view 2>/dev/null) || return 1
    grep -oP 'License type:\s*\K\S+' <<<"$out" | tr -d '.' | head -1
}

# does_container_exist <container_full_name> [<user>]
#   Container name must be like '\\.\HDIMAGE\<UUID> копия' (full output of -fqcn).
#   Defaults to running as $SRV_USER if set, else root.
does_container_exist() {
    local container="$1"
    local user="${2:-${SRV_USER:-root}}"
    local out
    if [[ "$user" == "root" ]]; then
        out=$(/opt/cprocsp/bin/amd64/csptest \
            -keyset -enum_containers -fqcn -verifycontext 2>/dev/null) || return 1
    else
        out=$(sudo -u "$user" /opt/cprocsp/bin/amd64/csptest \
            -keyset -enum_containers -fqcn -verifycontext 2>/dev/null) || return 1
    fi
    grep -qF "$container" <<<"$out"
}

# is_cert_bound <thumbprint_sha1>
#   Check that certificate with given SHA1 thumbprint has "Ссылка на ключ : Есть"
is_cert_bound() {
    log_fatal "TODO(v0.1): is_cert_bound implementation pending — needs real cert in store"
}

# does_container_have_password <container_full_name> [<user>]
#   Run `csptest -passwd -pininfo` and parse output.
#   Format of -pininfo not yet captured — see Notion: VM facts (Round 2).
#   Will be filled in once we have real container on test VM.
does_container_have_password() {
    log_fatal "TODO(v0.1): does_container_have_password — pininfo format pending"
}

# =============================================================================
# CA-сертификаты
# =============================================================================

# is_ca_certs_ok — hash symlinks count > 100
is_ca_certs_ok() {
    local count
    count=$(get_ca_certs_count)
    (( count > 100 ))
}

# get_ca_certs_count — print number of *.0 hash symlinks in /etc/ssl/certs
get_ca_certs_count() {
    # shellcheck disable=SC2012
    ls /etc/ssl/certs/*.0 2>/dev/null | wc -l
}

# =============================================================================
# 1С
# =============================================================================

# is_user_1c_running — ragent process exists
is_user_1c_running() {
    pgrep -f '/opt/1cv8/.*/ragent' >/dev/null 2>&1
}

# get_1c_user — print user owning ragent process; "unknown" if not found
#   Tries multiple methods:
#     1. ps for ragent owner
#     2. systemctl show srv1cv8-*@default.service
get_1c_user() {
    local user
    # Method 1: from running ragent
    user=$(ps -eo user,cmd | awk '/[r]agent/ {print $1; exit}')
    if [[ -n "$user" ]]; then
        printf '%s' "$user"
        return 0
    fi
    # Method 2: from systemd unit
    local unit
    unit=$(get_1c_service_unit)
    if [[ "$unit" != "unknown" ]]; then
        user=$(systemctl show "$unit" -p User --value 2>/dev/null)
        if [[ -n "$user" ]]; then
            printf '%s' "$user"
            return 0
        fi
    fi
    printf 'unknown'
    return 1
}

# is_1c_service_active — at least one srv1cv8-*@default.service is active
is_1c_service_active() {
    local unit
    unit=$(get_1c_service_unit)
    [[ "$unit" != "unknown" ]]
}

# get_1c_service_unit — print active 1С service unit name
#   Real format from <your-host>: srv1cv8-8.5.1.1302@default.service
#   If multiple running, take the first.
#   If only loaded but not running, take the first loaded.
#   Returns "unknown" if nothing found.
get_1c_service_unit() {
    local unit
    # First try running
    unit=$(systemctl list-units --type=service --state=running --no-legend 2>/dev/null \
           | awk '/srv1cv8-[0-9.]+@default\.service/ {print $1; exit}')
    if [[ -n "$unit" ]]; then
        printf '%s' "$unit"
        return 0
    fi
    # Then try loaded
    unit=$(systemctl list-units --type=service --state=loaded --no-legend 2>/dev/null \
           | awk '/srv1cv8-[0-9.]+@default\.service/ {print $1; exit}')
    if [[ -n "$unit" ]]; then
        printf '%s' "$unit"
        return 0
    fi
    printf 'unknown'
    return 1
}

# =============================================================================
# Filesystem
# =============================================================================

# path_readable <path> — exists and readable by current user
path_readable() {
    [[ -r "$1" ]]
}

# is_disk_space_ok <path> <required_mb>
is_disk_space_ok() {
    local path="$1"
    local required_mb="$2"
    local available_mb
    available_mb=$(df -BM --output=avail "$path" 2>/dev/null | tail -1 | tr -d 'M ')
    [[ -n "$available_mb" ]] && (( available_mb >= required_mb ))
}
