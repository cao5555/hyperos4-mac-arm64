#!/usr/bin/env bash
# ==============================================================================
# HyperOS 4 Post-Boot Setup Script
# Run after HyperOS 4 boots to configure Wi-Fi, 120Hz refresh rate, snappy
# animations, and AOT speed compilation for core system UI packages.
# ==============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/env.sh"

echo "==> Waiting for HyperOS 4 device..."
adb wait-for-device
for _ in $(seq 1 60); do
  if [ "$(adb shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = "1" ]; then
    break
  fi
  sleep 1
done

echo "==> Connecting AndroidWifi..."
adb shell "cmd wifi connect-network AndroidWifi open" || true

echo "==> Configuring 120Hz refresh rate, animation scales, and screen timeout..."
adb shell "
settings put system peak_refresh_rate 120.0
settings put system min_refresh_rate 120.0
settings put system user_refresh_rate 120
settings put secure miui_refresh_rate 120
settings put global window_animation_scale 0.75
settings put global transition_animation_scale 0.75
settings put global animator_duration_scale 0.75
settings put system screen_off_timeout 1800000
"

echo "==> Running AOT speed compilation on core HyperOS 4 UI packages..."
for pkg in com.miui.home com.android.systemui com.android.settings com.miui.gallery com.miui.calculator; do
  echo -n "  Compiling $pkg ... "
  adb shell "cmd package compile -m speed -f $pkg" || true
done

echo "==> Post-boot setup complete!"
