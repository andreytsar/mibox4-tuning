#!/usr/bin/env bash
set -Eeuo pipefail

# Daily Mi Box 4 maintenance over Wi-Fi ADB (designed for Raspberry Pi / Linux cron).
# Configure via environment variables:
#   TV_MAC       - Mi Box Wi-Fi MAC address for ARP lookup (optional)
#   FALLBACK_IP  - Static or last-known Mi Box IP address (required if TV_MAC is unset)
#   ADB_PORT     - ADB TCP port (default: 5555)
#   WIFI_IFACE   - Local network interface to query ARP neighbor table (default: wlan0)
#   LOG_FILE                 - Log file path (default: $HOME/.local/state/mibox-daily-cleanup.log)
#   CACHE_TRIM_THRESHOLD_MB  - Only run pm trim-caches when /data free < MB (default: 1024)
#   MAX_CACHED_PROCESSES     - Enforce ActivityManager max_cached_processes (default: 4)

export HOME="${HOME:-$(eval echo ~)}"
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

TV_MAC="${TV_MAC:-}"
FALLBACK_IP="${FALLBACK_IP:-192.168.1.50}"
ADB_PORT="${ADB_PORT:-5555}"
WIFI_IFACE="${WIFI_IFACE:-wlan0}"
LOG_DIR="${HOME}/.local/state"
LOG_FILE="${LOG_FILE:-${LOG_DIR}/mibox-daily-cleanup.log}"
CACHE_TRIM_THRESHOLD_MB="${CACHE_TRIM_THRESHOLD_MB:-1024}"
MAX_CACHED_PROCESSES="${MAX_CACHED_PROCESSES:-4}"

mkdir -p "$(dirname "${LOG_FILE}")"

log() {
    printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >> "${LOG_FILE}"
}

on_error() {
    local rc=$?
    local line="${1:-?}"
    local cmd="${2:-unknown}"
    log "ERROR: unexpected failure (exit ${rc}) at line ${line}: ${cmd}"
}
trap 'on_error "${LINENO}" "${BASH_COMMAND}"' ERR

# Keep log file bounded to the last 200 lines
if [[ -f "${LOG_FILE}" ]]; then
    tail -n 200 "${LOG_FILE}" > "${LOG_FILE}.tmp" && mv "${LOG_FILE}.tmp" "${LOG_FILE}"
fi

# Resolve TV IP from neighbor table by MAC if provided (check WIFI_IFACE first, then all interfaces), otherwise use FALLBACK_IP
TV_IP=""
if [[ -n "${TV_MAC}" ]]; then
    TV_IP="$( (ip -4 neigh show dev "${WIFI_IFACE}" 2>/dev/null || true) | awk -v mac="${TV_MAC}" 'tolower($0) ~ tolower(mac) {print $1; exit}' )"
    if [[ -z "${TV_IP}" ]]; then
        TV_IP="$( (ip -4 neigh show 2>/dev/null || true) | awk -v mac="${TV_MAC}" 'tolower($0) ~ tolower(mac) {print $1; exit}' )"
    fi
fi
if [[ -z "${TV_IP}" ]]; then
    TV_IP="${FALLBACK_IP}"
fi
TARGET="${TV_IP}:${ADB_PORT}"

cleanup_disconnect() {
    [[ -n "${TARGET:-}" ]] && timeout 5 adb disconnect "${TARGET}" >/dev/null 2>&1 || true
}
trap cleanup_disconnect EXIT

# Retry Wi-Fi ADB connection up to 5 times (Mi Box Wi-Fi power-save can drop initial ARP/SYN)
state=""
out=""
for _attempt in 1 2 3 4 5; do
    ping -c 2 -W 1 "${TV_IP}" >/dev/null 2>&1 || true
    timeout 5 adb disconnect "${TARGET}" >/dev/null 2>&1 || true
    out="$(timeout 15 adb connect "${TARGET}" 2>&1 || true)"
    state="$(timeout 10 adb -s "${TARGET}" get-state 2>&1 || true)"
    if [[ "${state}" == "device" ]]; then
        break
    fi
    sleep 5
done

if [[ "${state}" != "device" ]]; then
    log "SKIP: ${TARGET} state is '${state}' after 5 attempts (last connect: ${out})"
    exit 0
fi

# Skip if Play Store is currently open in the foreground
focus="$(timeout 10 adb -s "${TARGET}" shell 'dumpsys window | grep -m1 mCurrentFocus' 2>/dev/null || true)"
if [[ "${focus}" == *"com.android.vending"* ]]; then
    log "SKIP: Play Store is currently in foreground on ${TARGET}"
    exit 0
fi

# Force-stop Play Store to prevent bgExecutor stalls over long uptimes
if ! timeout 15 adb -s "${TARGET}" shell am force-stop com.android.vending; then
    log "ERROR: am force-stop failed on ${TARGET}"
    exit 1
fi

# Only trim app caches if /data free space drops below CACHE_TRIM_THRESHOLD_MB
# (Preserves YouTube TV Cobalt JS/bytecode/thumbnail cache for fast homescreen loads)
avail_kb="$(timeout 10 adb -s "${TARGET}" shell "df -k /data | awk 'NR==2 {print \$4}'" 2>/dev/null | tr -d '\r' || true)"
avail_mb="$(( ${avail_kb:-0} / 1024 ))"
cache_action="preserved caches"
if [[ -n "${avail_kb}" && "${avail_mb}" -lt "${CACHE_TRIM_THRESHOLD_MB}" ]]; then
    if ! timeout 30 adb -s "${TARGET}" shell pm trim-caches 10G; then
        log "WARN: force-stopped com.android.vending, but pm trim-caches failed on ${TARGET}"
        exit 1
    fi
    cache_action="trimmed caches (was ${avail_mb}MB < ${CACHE_TRIM_THRESHOLD_MB}MB)"
fi

# Enforce max_cached_processes and OOM re-ranking (clears firmware mOverrideMaxCachedProcesses=32)
am_settings="$(timeout 15 adb -s "${TARGET}" shell 'dumpsys activity settings | grep -E "CUR_MAX_CACHED_PROCESSES=|mOverrideMaxCachedProcesses=|use_oom_re_ranking="' 2>/dev/null | tr -d '\r' || true)"
cur_max_cached="$(awk -F= '/CUR_MAX_CACHED_PROCESSES=/{print $2; exit}' <<< "${am_settings}")"
override_max_cached="$(awk -F= '/mOverrideMaxCachedProcesses=/{print $2; exit}' <<< "${am_settings}")"
oom_rerank="$(awk -F= '/use_oom_re_ranking=/{print $2; exit}' <<< "${am_settings}")"

if [[ "${oom_rerank}" != "true" ]]; then
    timeout 15 adb -s "${TARGET}" shell 'device_config put activity_manager use_oom_re_ranking true' >/dev/null 2>&1 || true
fi

proc_limit_action="max_cached=${cur_max_cached:-unknown} ok"
if [[ "${cur_max_cached}" != "${MAX_CACHED_PROCESSES}" || ( -n "${override_max_cached}" && "${override_max_cached}" != "-1" ) ]]; then
    timeout 15 adb -s "${TARGET}" shell "
        settings put global activity_manager_constants max_cached_processes=${MAX_CACHED_PROCESSES}
        device_config put activity_manager max_cached_processes ${MAX_CACHED_PROCESSES}
    " >/dev/null 2>&1 || true

    tx_code="$(timeout 30 adb -s "${TARGET}" shell '
        oatdump --oat-file=/system/framework/arm/boot-framework.oat \
            --class-filter="IActivityManager\$Stub\$Proxy" \
            --method-filter="setProcessLimit" \
            --no-disassemble 2>/dev/null \
        | awk "/setProcessLimit\\(int\\)/, /transact\\(/" \
        | sed -n "s/.*const\/16 v[0-9]*, #+\([0-9]*\).*/\1/p" \
        | head -n 1
    ' 2>/dev/null | tr -d '\r' || true)"

    if [[ "${tx_code}" =~ ^[0-9]+$ ]]; then
        timeout 15 adb -s "${TARGET}" shell "service call activity ${tx_code} i32 -1" >/dev/null 2>&1 || true
        new_max_cached="$(timeout 10 adb -s "${TARGET}" shell "dumpsys activity settings | awk -F= '/CUR_MAX_CACHED_PROCESSES=/{print \$2; exit}'" 2>/dev/null | tr -d '\r' || true)"
        proc_limit_action="enforced max_cached=${new_max_cached:-unknown} (tx=${tx_code})"
    else
        proc_limit_action="WARN: could not verify setProcessLimit tx_code"
    fi
fi

# Kill safe-to-kill cached/background processes to release RAM & ZRAM pages
if ! timeout 15 adb -s "${TARGET}" shell am kill-all; then
    log "WARN: am kill-all failed on ${TARGET}"
fi

# Ask remaining long-lived processes to release cached bitmaps/GPU buffers
# Try COMPLETE for background processes, fall back to RUNNING_CRITICAL for foreground/persistent ones
timeout 20 adb -s "${TARGET}" shell '
for proc in com.android.tv.settings com.google.android.inputmethod.latin com.google.android.gms com.spocky.projengmenu com.android.systemui com.google.android.apps.mediashell; do
    cmd activity send-trim-memory "$proc" COMPLETE >/dev/null 2>&1 || \
    cmd activity send-trim-memory "$proc" RUNNING_CRITICAL >/dev/null 2>&1 || true
done
' >/dev/null 2>&1 || true

avail="$(timeout 10 adb -s "${TARGET}" shell "df -h /data | awk 'NR==2 {print \$4}'" 2>/dev/null | tr -d '\r' || true)"
mem_avail="$(timeout 10 adb -s "${TARGET}" shell "awk '/MemAvailable:/ {printf \"%dMB\", \$2/1024}' /proc/meminfo" 2>/dev/null | tr -d '\r' || true)"
log "OK: cleaned com.android.vending, ${cache_action}, ${proc_limit_action}, ran am kill-all + send-trim-memory on ${TARGET} (/data avail: ${avail:-unknown}, MemAvail: ${mem_avail:-unknown})"
