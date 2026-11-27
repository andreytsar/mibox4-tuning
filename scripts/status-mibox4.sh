#!/usr/bin/env bash
set -euo pipefail

# Quick health, RAM/ZRAM, process-limit, storage, and AOT status check for Mi Box 4.

TARGET="${1:-}"
if [[ -z "${TARGET}" ]]; then
    echo "Usage: status-mibox4.sh <HOST[:PORT]>" >&2
    exit 1
fi
if [[ "${TARGET}" != *:* ]]; then
    TARGET="${TARGET}:5555"
fi

adb connect "${TARGET}" >/dev/null
state="$(adb -s "${TARGET}" get-state 2>&1 || true)"
if [[ "${state}" != "device" ]]; then
    echo "ERROR: ${TARGET} is not ready (state='${state}')." >&2
    exit 1
fi

adb -s "${TARGET}" shell '
echo "=== DEVICE ==="
echo "Model:   $(getprop ro.product.model) ($(getprop ro.product.device))"
echo "Android: $(getprop ro.build.version.release) ($(getprop ro.build.display.id))"
echo "Kernel:  $(uname -r)"
echo "Uptime:  $(uptime)"

echo ""
echo "=== POWER & FOCUS ==="
dumpsys power | grep -E "mWakefulness=|mHoldingDisplaySuspendBlocker" | head -n 4
dumpsys window | grep -m1 "mCurrentFocus"

echo ""
echo "=== MEMORY & ZRAM ==="
dumpsys meminfo | grep -A 6 "Total RAM:"

echo ""
echo "=== TOP 10 PROCESSES BY PSS ==="
dumpsys meminfo | grep -A 11 "Total PSS by process:"

echo ""
echo "=== STORAGE (/data) ==="
df -h /data

echo ""
echo "=== PROCESS LIMIT & ANIMATIONS ==="
dumpsys activity settings | grep -E "CUR_MAX_CACHED_PROCESSES|CUR_MAX_EMPTY_PROCESSES|use_compaction"
echo "window_animation_scale=$(settings get global window_animation_scale)"
echo "transition_animation_scale=$(settings get global transition_animation_scale)"
echo "animator_duration_scale=$(settings get global animator_duration_scale)"

echo ""
echo "=== WIFI ==="
dumpsys wifi | grep -m1 "mWifiInfo SSID:"

echo ""
echo "=== CORE APPS AOT STATUS ==="
for p in com.spocky.projengmenu com.google.android.youtube.tv com.netflix.ninja com.spotify.tv.android org.videolan.vlc com.disney.disneyplus; do
    st="$(dumpsys package "$p" 2>/dev/null | grep "status=" | head -n 1)"
    if [ -n "$st" ]; then
        echo "  $p:$st"
    fi
done
'
