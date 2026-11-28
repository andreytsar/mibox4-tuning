#!/usr/bin/env bash
set -euo pipefail

# Safe revert script for Mi Box 4 optimizations applied by optimize-mibox4.sh.

TARGET="${1:-}"
if [[ -z "${TARGET}" ]]; then
    echo "Usage: revert-mibox4.sh <HOST[:PORT]>" >&2
    exit 1
fi
if [[ "${TARGET}" != *:* ]]; then
    TARGET="${TARGET}:5555"
fi

echo "==> Connecting to ${TARGET}..."
adb connect "${TARGET}" >/dev/null
state="$(adb -s "${TARGET}" get-state 2>&1 || true)"
if [[ "${state}" != "device" ]]; then
    echo "ERROR: ${TARGET} is not ready (state='${state}')." >&2
    exit 1
fi

echo "==> Restoring animation, scanning, and process limit defaults..."
adb -s "${TARGET}" shell '
    settings put global window_animation_scale 1.0
    settings put global transition_animation_scale 1.0
    settings put global animator_duration_scale 1.0
    settings put global wifi_scan_always_enabled 1
    settings put global netstats_enabled 1
    settings put global package_verifier_enable 1
    settings put global verifier_verify_adb_installs 1
    settings put secure screensaver_enabled 1
    settings delete global activity_manager_constants
    settings put global device_config_sync_disabled 0
    device_config set_sync_disabled_for_tests none 2>/dev/null || true
    device_config delete activity_manager max_cached_processes 2>/dev/null || true
'

echo "==> Resetting background appops restrictions..."
for pkg in com.android.vending com.netflix.ninja com.spotify.tv.android com.disney.disneyplus com.google.android.youtube.tv; do
    adb -s "${TARGET}" shell "cmd appops set ${pkg} RUN_ANY_IN_BACKGROUND default; cmd appops set ${pkg} RUN_IN_BACKGROUND default" >/dev/null 2>&1 || true
done

echo "==> Re-enabling all user-disabled packages..."
disabled="$(adb -s "${TARGET}" shell pm list packages -d | tr -d '\r' | sed 's/^package://')"
for pkg in ${disabled}; do
    adb -s "${TARGET}" shell "pm enable ${pkg}" >/dev/null 2>&1 || true
done

echo "==> Revert complete. Reboot the Mi Box to apply default ActivityManager settings."
