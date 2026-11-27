# Mi Box 4 (`oneday`) Hardware Profile & Technical Notes

## Hardware Specifications (Verified via ADB)

- **Model / Codename:** Xiaomi Mi Box S 1st Gen (`MIBOX4`, `oneday`, MDZ-22-AB)
- **SoC:** Amlogic S905X-H (`ro.hardware=amlogic`)
- **CPU:** Quad-core ARM Cortex-A53 (`CPU part: 0xd03`, ARMv8 rev 4), running a **32-bit (`armeabi-v7a`)** Android TV 12 userspace on Linux `4.9.269`
- **GPU:** ARM Mali-450 MP (`OpenGL ES 2.0`, 5 cores)
- **RAM:** 2 GB DDR3 (`1,983 MB` visible to Linux + `384 MB` ZRAM swap)
- **Storage:** 8 GB eMMC (`5.0 GiB` usable `/data`)
- **Wi-Fi / BT:** Broadcom `dhd` dual-band Wi-Fi 5 (802.11a/b/g/n/ac, 2.4 GHz & 5 GHz) + Bluetooth 4.2
- **DRM:** Widevine L1 (`android.hardware.drm@1.4-service.widevine`)

---

## Key Engineering Findings

### 1. Why `max_cached_processes=4` Can Silently Stay at `32`
On Android 12 (`ActivityManagerConstants.java`), `CUR_MAX_CACHED_PROCESSES` is computed as:

```java
CUR_MAX_CACHED_PROCESSES = mOverrideMaxCachedProcesses < 0
    ? deviceConfigOrCustomizedValue
    : mOverrideMaxCachedProcesses;
```

Even when both `settings global activity_manager_constants` and `device_config activity_manager max_cached_processes` are set to `4`, if `mOverrideMaxCachedProcesses` is `32` (for example after touching Developer Options → *Background process limit*), `CUR_MAX_CACHED_PROCESSES` stays locked at `32`.

Calling `IActivityManager.setProcessLimit(-1)` clears the runtime override so `device_config` takes effect immediately (`CUR_MAX_CACHED_PROCESSES=4`, `CUR_MAX_EMPTY_PROCESSES=2`). On this firmware (`STTC.230106.001.4560`, API 31), `IActivityManager$Stub$Proxy.setProcessLimit(int)` uses Binder transaction code `44`, which `scripts/optimize-mibox4.sh` verifies dynamically from `/system/framework/arm/boot-framework.oat` before invoking.

### 2. Why Idle Load Average Sits Around `~2.7`
`uptime` frequently reports a load average of `2.5–2.8` even while CPU usage is only `10–15%`. This is normal on Amlogic Linux 4.9 kernels: kernel threads (`[vmap_thread]`, `[videosync]`) rest in uninterruptible sleep (`D` state), which Linux includes in load-average calculations.

### 3. Why Android 12 App Freezer (`cached_apps_freezer`) Cannot Be Enabled
The Mi Box 4's Linux `4.9.269` kernel lacks cgroup v2 `cgroup.freeze` support (`/sys/fs/cgroup/cgroup.freeze` does not exist), so `use_freezer` remains `false`. Cached-app compaction (`use_compaction=true`) **is** supported and active.

### 4. Non-Root Limits on `Lost RAM` and `ZRAM`
- `Lost RAM` (~115–135 MB on Amlogic) mostly reflects Mali-450 GPU allocations, ION/CMA video decoder pools, and kernel slab overhead. Only a reboot fully resets kernel/driver allocations without root.
- ZRAM (~58 MB physical RAM for ~174 MB swapped = ~3.0–3.4× compression) is beneficial on a 2 GB device; `am kill-all` + `send-trim-memory` frees swapped pages belonging to killable processes without needing root `swapoff`/`swapon`.

### 5. Optional Further Improvements
- **Disable Ambient Mode (`com.google.android.backdrop`)** + `screensaver_enabled=0`: frees ~57 MB PSS (~124 MB RSS) if you don't use screensaver slideshows.
- **Use 5 GHz Wi-Fi (802.11ac) or USB-to-Ethernet:** avoids 2.4 GHz (65–72 Mbps link) bottlenecks for high-bitrate streaming and seeking.
- **Optional additional debloat (if unused):** `com.google.android.apps.mediashell` (Chromecast built-in, ~28–69 MB), `com.amazon.amazonvideo.livingroom`, `com.google.android.youtube.tvmusic`.
