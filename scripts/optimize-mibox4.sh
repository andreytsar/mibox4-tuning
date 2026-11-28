#!/usr/bin/env bash
set -euo pipefail

# Full non-root ADB optimization script for Xiaomi Mi Box 4 / Mi Box S (oneday, Android TV 12).
# Safe and idempotent: checks installed packages before modifying them and supports --dry-run.

DRY_RUN=0
DO_SETTINGS=0
DO_PROCESS_LIMIT=0
DO_DEBLOAT=0
DO_DISABLE_STOCK_LAUNCHER=0
DO_BG_RESTRICT=0
DO_AOT_COMPILE=0
DO_CLEAN=0
TARGET=""

usage() {
    cat <<'EOF'
Usage: optimize-mibox4.sh [OPTIONS] <HOST[:PORT]>

Options:
  --all                    Run all optimization modules (except disabling stock launcher)
  --settings               Disable animations, telemetry, Wi-Fi/location scanning; enable compaction
  --process-limit          Enforce max_cached_processes=4 and clear mOverrideMaxCachedProcesses
  --debloat                Disable Xiaomi/Google TV bloatware and telemetry packages
  --disable-stock-launcher Also disable com.google.android.tvlauncher (only if alt launcher is enabled)
  --bg-restrict            Set RUN_ANY_IN_BACKGROUND=ignore on Play Store and streaming apps
  --aot-compile            AOT-compile installed core launcher/streaming apps with -m speed
  --clean                  Run pm trim-caches, am kill-all, and send-trim-memory
  --dry-run                Print ADB commands without executing them
  -h, --help               Show this help

Example:
  ./scripts/optimize-mibox4.sh --all 192.168.1.50:5555
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --all)
            DO_SETTINGS=1
            DO_PROCESS_LIMIT=1
            DO_DEBLOAT=1
            DO_BG_RESTRICT=1
            DO_AOT_COMPILE=1
            DO_CLEAN=1
            shift
            ;;
        --settings) DO_SETTINGS=1; shift ;;
        --process-limit) DO_PROCESS_LIMIT=1; shift ;;
        --debloat) DO_DEBLOAT=1; shift ;;
        --disable-stock-launcher) DO_DISABLE_STOCK_LAUNCHER=1; shift ;;
        --bg-restrict) DO_BG_RESTRICT=1; shift ;;
        --aot-compile) DO_AOT_COMPILE=1; shift ;;
        --clean) DO_CLEAN=1; shift ;;
        --dry-run) DRY_RUN=1; shift ;;
        -h|--help) usage; exit 0 ;;
        -*)
            echo "Unknown option: $1" >&2
            usage >&2
            exit 1
            ;;
        *)
            TARGET="$1"
            shift
            ;;
    esac
done

if [[ -z "${TARGET}" ]]; then
    usage >&2
    exit 1
fi

if [[ "${TARGET}" != *:* ]]; then
    TARGET="${TARGET}:5555"
fi

if [[ $((DO_SETTINGS + DO_PROCESS_LIMIT + DO_DEBLOAT + DO_BG_RESTRICT + DO_AOT_COMPILE + DO_CLEAN)) -eq 0 ]]; then
    echo "No module selected. Pass --all or one or more module flags." >&2
    usage >&2
    exit 1
fi

run_adb() {
    if [[ "${DRY_RUN}" -eq 1 ]]; then
        printf '[dry-run] adb -s %s %s\n' "${TARGET}" "$*"
    else
        adb -s "${TARGET}" "$@"
    fi
}

adb_shell() {
    if [[ "${DRY_RUN}" -eq 1 ]]; then
        printf '[dry-run] adb -s %s shell %s\n' "${TARGET}" "$*"
    else
        adb -s "${TARGET}" shell "$@"
    fi
}

echo "==> Connecting to ${TARGET}..."
if [[ "${DRY_RUN}" -eq 0 ]]; then
    adb connect "${TARGET}" >/dev/null
    state="$(adb -s "${TARGET}" get-state 2>&1 || true)"
    if [[ "${state}" != "device" ]]; then
        echo "ERROR: ${TARGET} is not ready (state='${state}'). Check Wi-Fi/ADB authorization." >&2
        exit 1
    fi
    INSTALLED_PKGS="$(adb -s "${TARGET}" shell pm list packages | tr -d '\r' | sed 's/^package://')"
else
    INSTALLED_PKGS=""
fi

is_installed() {
    local pkg="$1"
    if [[ "${DRY_RUN}" -eq 1 ]]; then
        return 0
    fi
    grep -Fxq "${pkg}" <<< "${INSTALLED_PKGS}"
}

# 1. System & UI responsiveness settings
if [[ "${DO_SETTINGS}" -eq 1 ]]; then
    echo "==> [settings] Applying UI, telemetry, scanning, and memory compaction settings..."
    adb_shell '
        # Zero animation scales for instant UI transitions
        settings put global window_animation_scale 0.0
        settings put global transition_animation_scale 0.0
        settings put global animator_duration_scale 0.0

        # Disable background Wi-Fi/location scanning and telemetry
        settings put global wifi_scan_always_enabled 0
        settings put global wifi_wakeup_enabled 0
        settings put global wifi_networks_available_notification_on 0
        settings put global network_recommendations_enabled 0
        settings put global netstats_enabled 0
        settings put global user_experience_enabled 0
        settings put global upload_apk_enable 0
        settings put global package_verifier_enable 0
        settings put global verifier_verify_adb_installs 0
        settings put global patchwall_enable false
        settings put secure location_mode 0
        settings put secure screensaver_enabled 0

        # Ensure ZRAM and cached-app compaction are active
        settings put global zram_enabled 1
        device_config put activity_manager use_compaction true
    '
fi

# 2. Enforce max_cached_processes=4 and clear any mOverrideMaxCachedProcesses lock
if [[ "${DO_PROCESS_LIMIT}" -eq 1 ]]; then
    echo "==> [process-limit] Enforcing max_cached_processes=4..."
    adb_shell '
        settings put global activity_manager_constants max_cached_processes=4
        device_config put activity_manager max_cached_processes 4
        settings put global device_config_sync_disabled 1
        device_config set_sync_disabled_for_tests persistent 2>/dev/null || true
    '

    if [[ "${DRY_RUN}" -eq 1 ]]; then
        echo "[dry-run] Inspect boot-framework.oat for IActivityManager.setProcessLimit transaction code and call with -1"
    else
        # Safely extract the exact Binder transaction code for setProcessLimit(int) from this device's framework
        tx_code="$(adb -s "${TARGET}" shell '
            oatdump --oat-file=/system/framework/arm/boot-framework.oat \
                --class-filter="IActivityManager\$Stub\$Proxy" \
                --method-filter="setProcessLimit" \
                --no-disassemble 2>/dev/null \
            | awk "/setProcessLimit\\(int\\)/, /transact\\(/" \
            | sed -n "s/.*const\/16 v[0-9]*, #+\([0-9]*\).*/\1/p" \
            | head -n 1
        ' | tr -d '\r')"

        if [[ "${tx_code}" =~ ^[0-9]+$ ]]; then
            echo "    Verified IActivityManager.setProcessLimit transaction code: ${tx_code}"
            adb -s "${TARGET}" shell "service call activity ${tx_code} i32 -1" >/dev/null
            adb -s "${TARGET}" shell 'dumpsys activity settings | grep -E "CUR_MAX_CACHED_PROCESSES|CUR_MAX_EMPTY_PROCESSES"'
        else
            echo "    WARN: Could not verify setProcessLimit transaction code on this firmware; skipped runtime override clear."
        fi
    fi
fi

# 3. Debloat Xiaomi / Google TV unused packages
if [[ "${DO_DEBLOAT}" -eq 1 ]]; then
    echo "==> [debloat] Disabling Xiaomi/Google TV bloatware and unused system stubs..."
    DEBLOAT_PKGS=(
        # Xiaomi / MiTV telemetry, PatchWall & bloat
        android.autoinstalls.config.xioami.mibox3
        com.miui.tv.analytics
        com.xiaomi.statistic
        com.xiaomi.tvqs.overseas
        com.xiaomi.mitv.updateservice
        com.xiaomo.tv.milegal
        com.xm.webcontent
        com.mitv.download.service
        com.mitv.dream
        com.mitv.milinkservice
        com.mitv.tvhome.atv
        com.mitv.tvhome.michannel
        com.mitv.tvhome.mitvplus
        com.mitv.videoplayer

        # Google TV / Android TV bloat & unused services
        com.google.android.backdrop
        com.google.android.feedback
        com.google.android.katniss
        com.google.android.marvin.talkback
        com.google.android.onetimeinitializer
        com.google.android.partnersetup
        com.google.android.syncadapters.calendar
        com.google.android.tts
        com.google.android.tungsten.setupwraith
        com.google.android.tvrecommendations
        com.google.android.videos

        # Unused AOSP services on a TV box
        com.android.backupconfirm
        com.android.camera2
        com.android.dreams.basic
        com.android.managedprovisioning
        com.android.printspooler
        com.android.providers.calendar
        com.android.providers.tv
        com.android.settings.intelligence
        com.android.sharedstoragebackup
        com.android.statementservice
        com.android.wallpaperbackup
        com.dsi.ant.service.socket
    )

    for pkg in "${DEBLOAT_PKGS[@]}"; do
        if is_installed "${pkg}"; then
            adb_shell "pm disable-user --user 0 ${pkg}" >/dev/null || true
        fi
    done

    if [[ "${DO_DISABLE_STOCK_LAUNCHER}" -eq 1 ]]; then
        if [[ "${DRY_RUN}" -eq 1 ]]; then
            echo "[dry-run] Verify alternative launcher enabled, then disable com.google.android.tvlauncher"
        else
            enabled_pkgs="$(adb -s "${TARGET}" shell pm list packages -e | tr -d '\r' | sed 's/^package://')"
            if grep -Eq '^(com\.spocky\.projengmenu|me\.efesser\.flauncher)$' <<< "${enabled_pkgs}"; then
                echo "    Alternative launcher detected; disabling com.google.android.tvlauncher..."
                adb -s "${TARGET}" shell pm disable-user --user 0 com.google.android.tvlauncher >/dev/null || true
            else
                echo "    SKIP: No alternative launcher (Projectivy/FLauncher) enabled; keeping stock launcher safe."
            fi
        fi
    fi
fi

# 4. Restrict background activity for Play Store & streaming apps
if [[ "${DO_BG_RESTRICT}" -eq 1 ]]; then
    echo "==> [bg-restrict] Restricting background execution for Play Store and streaming apps..."
    # Note: com.google.android.youtube.tv is intentionally excluded; restricting background
    # execution on Cobalt forces slow cold JS-engine boots on Cortex-A53.
    BG_RESTRICT_PKGS=(
        com.android.vending
        com.netflix.ninja
        com.spotify.tv.android
        com.disney.disneyplus
    )
    for pkg in "${BG_RESTRICT_PKGS[@]}"; do
        if is_installed "${pkg}"; then
            adb_shell "cmd appops set ${pkg} RUN_ANY_IN_BACKGROUND ignore && cmd appops set ${pkg} RUN_IN_BACKGROUND ignore" || true
        fi
    done
fi

# 5. AOT-compile core launcher & streaming apps with `speed`
if [[ "${DO_AOT_COMPILE}" -eq 1 ]]; then
    echo "==> [aot-compile] Compiling installed core apps with -m speed (may take 1-3 minutes)..."
    AOT_PKGS=(
        com.spocky.projengmenu
        com.google.android.youtube.tv
        com.netflix.ninja
        com.spotify.tv.android
        org.videolan.vlc
        com.disney.disneyplus
    )
    for pkg in "${AOT_PKGS[@]}"; do
        if is_installed "${pkg}"; then
            echo "    Compiling ${pkg}..."
            adb_shell "cmd package compile -m speed -f ${pkg}" || true
        fi
    done
fi

# 6. Cache & live memory cleanup
if [[ "${DO_CLEAN}" -eq 1 ]]; then
    echo "==> [clean] Killing cached processes, sending trim-memory (and trimming caches only if /data < 1024 MB)..."
    adb_shell '
        avail_kb="$(df -k /data | awk "NR==2 {print \$4}")"
        if [ -n "$avail_kb" ] && [ "$avail_kb" -lt 1048576 ]; then
            pm trim-caches 10G >/dev/null 2>&1 || true
        fi
        am kill-all >/dev/null 2>&1 || true
        for proc in com.android.tv.settings com.google.android.inputmethod.latin com.google.android.gms com.spocky.projengmenu com.android.systemui com.google.android.apps.mediashell; do
            cmd activity send-trim-memory "$proc" COMPLETE >/dev/null 2>&1 || \
            cmd activity send-trim-memory "$proc" RUNNING_CRITICAL >/dev/null 2>&1 || true
        done
    '
fi

echo "==> Done."
