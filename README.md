# Mi Box 4 / Mi Box S (`oneday`) — Android TV 12 Tuning Suite

A practical, non-root ADB optimization toolkit and Raspberry Pi daily maintenance cron script for the **Xiaomi Mi Box S (1st Gen / `MIBOX4`, codename `oneday`, MDZ-22-AB)** running **Android TV 12**.

Built specifically for the Mi Box 4's hardware constraints (**Amlogic S905X-H quad-core Cortex-A53, Mali-450 MP GPU, 2 GB DDR3 RAM, 8 GB eMMC, 32-bit `armeabi-v7a` userspace**).

![Mi Box 4 Homescreen (Projectivy Launcher)](docs/homescreen.jpg)

## Real-World Results (Verified on MIBOX4 / Android TV 12)

| Metric | Before | After |
|---|---:|---:|
| Active cached process limit (`CUR_MAX_CACHED_PROCESSES`) | `32` (`16` empty) | **`4`** (`2` empty) |
| Uncached Free RAM | `183 MB` | **`691 MB`** (`+508 MB`) |
| Total Free RAM | `722 MB` | **`949 MB`** (`0 KB` cached PSS) |
| Used RAM | `1,263 MB` | **`1,025 MB`** (`-238 MB`) |
| ZRAM Swapped (Physical) | `203 MB` (`61 MB`) | **`174 MB`** (`58 MB`) |
| Lost RAM | `133 MB` | **`119 MB`** |
| Storage (`/data` after `speed` AOT compile of 6 apps) | `1.8 GB` (`37%`) | `2.0 GB` (`41%`, `2.9 GB` free) |

## Repository Structure

```text
mibox4-tuning/
├── scripts/
│   ├── optimize-mibox4.sh   # Full idempotent ADB optimization script (modular flags + --dry-run)
│   ├── revert-mibox4.sh     # Safe revert script to undo tweaks / re-enable disabled packages
│   ├── status-mibox4.sh     # Quick health & performance audit over ADB
│   └── rpi-daily-cleanup.sh # Scheduled Wi-Fi ADB maintenance script for a Raspberry Pi / Linux host
├── cron/
│   └── crontab.example      # Example daily 04:00 crontab entry
└── docs/
    ├── hardware-and-notes.md # Hardware breakdown & deep-dive technical notes
    └── homescreen.jpg        # Mi Box 4 homescreen screenshot (Projectivy Launcher)
```

## Prerequisites

1. Enable **Developer Options** on the Mi Box (`Settings → Device Preferences → About → Build` × 7).
2. Enable **USB debugging** (also enables ADB over TCP port `5555` on the Mi Box 4).
3. Install `adb` on your Linux / Raspberry Pi host (`sudo apt install adb`).
4. Connect and authorize once:
   ```bash
   adb connect <MIBOX_IP>:5555
   adb devices -l
   ```

## Usage

### 1. Check Current Status & Audit

```bash
./scripts/status-mibox4.sh <MIBOX_IP>:5555
```

### 2. Apply Optimizations

Preview what will run without modifying anything:

```bash
./scripts/optimize-mibox4.sh --dry-run <MIBOX_IP>:5555
```

Apply all optimizations:

```bash
./scripts/optimize-mibox4.sh --all <MIBOX_IP>:5555
```

Or run individual modules:

```bash
./scripts/optimize-mibox4.sh --settings <MIBOX_IP>:5555       # Zero animations, disable telemetry/scanning, enable compaction
./scripts/optimize-mibox4.sh --process-limit <MIBOX_IP>:5555  # Set max_cached_processes=4 and clear mOverrideMaxCachedProcesses=32
./scripts/optimize-mibox4.sh --debloat <MIBOX_IP>:5555        # Disable Xiaomi/Google TV bloat (safely skips stock launcher unless an alt launcher is installed)
./scripts/optimize-mibox4.sh --bg-restrict <MIBOX_IP>:5555    # Restrict Play Store & streaming apps in background (keeps YouTube warm)
./scripts/optimize-mibox4.sh --aot-compile <MIBOX_IP>:5555    # AOT-compile core launcher & streaming apps with `speed`
./scripts/optimize-mibox4.sh --clean <MIBOX_IP>:5555          # Run `am kill-all` + `trim-memory` (trims caches only if /data < 1 GB)
```

> **Safety guard:** `--debloat` will **not** disable the stock launcher (`com.google.android.tvlauncher`) unless an alternative launcher (such as Projectivy Launcher `com.spocky.projengmenu` or FLauncher `me.efesser.flauncher`) is installed and enabled, and you pass `--disable-stock-launcher`.

### 3. Daily Automated Cleanup from a Raspberry Pi (Cron)

Install `scripts/rpi-daily-cleanup.sh` on a Raspberry Pi (or any always-on Linux box on the same network):

```bash
mkdir -p ~/.local/bin
cp scripts/rpi-daily-cleanup.sh ~/.local/bin/mibox-daily-cleanup.sh
chmod +x ~/.local/bin/mibox-daily-cleanup.sh
```

Configure via environment variables in `crontab -e` (see [cron/crontab.example](cron/crontab.example)):

```cron
# Daily 04:00 Mi Box 4 maintenance over Wi-Fi ADB
0 4 * * * TV_MAC="aa:bb:cc:dd:ee:ff" FALLBACK_IP="192.168.1.50" WIFI_IFACE="wlan0" /home/$USER/.local/bin/mibox-daily-cleanup.sh
```

What the daily job does:
1. Resolves the Mi Box IP from the ARP neighbor table by MAC (with `FALLBACK_IP` fallback) and retries Wi-Fi ADB up to 5 times.
2. Skips if Google Play Store is currently open in the foreground.
3. Force-stops `com.android.vending` (prevents background executor stalls over multi-day uptimes).
4. Runs `pm trim-caches 10G` **only** if `/data` free space drops below `CACHE_TRIM_THRESHOLD_MB` (default `1024` MB), preserving YouTube TV's Cobalt JS/bytecode/thumbnail cache for fast homescreen loads.
5. Runs `am kill-all` to reclaim RAM and ZRAM pages from cached/background processes.
6. Runs `cmd activity send-trim-memory` (`COMPLETE` with `RUNNING_CRITICAL` fallback) on long-lived processes.
7. Logs `/data` free space and `MemAvailable` to `~/.local/state/mibox-daily-cleanup.log` (auto-trimmed to the last 200 lines).

### 4. Reverting Changes

To restore default settings, reset background restrictions, and re-enable disabled packages:

```bash
./scripts/revert-mibox4.sh <MIBOX_IP>:5555
```

## Notes & Deep Dive

See [docs/hardware-and-notes.md](docs/hardware-and-notes.md) for:
- Exact verified Mi Box 4 (`oneday`) hardware details
- Why `max_cached_processes=4` can silently stay at `32` (`mOverrideMaxCachedProcesses=32`) and how the script fixes it safely
- Why load average hovers around `~2.7` while idle (Amlogic `D`-state kernel threads — not CPU saturation)
- Why Android 12 App Freezer (`cached_apps_freezer`) is unsupported on this kernel (`4.9.269`)
- Optional further tweaks (Ambient Mode / `com.google.android.backdrop`, 5 GHz Wi-Fi / USB Ethernet)
