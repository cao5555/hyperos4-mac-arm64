#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/env.sh"

# Launch the HyperOS 4 ARM64 AVD (HVF + Apple Silicon Vulkan/Metal + 120Hz)
exec emulator \
  -avd hyperos4_test \
  -gpu host \
  -feature GuestAngle \
  -vsync-rate 120 \
  -crash-report-mode never \
  -no-snapshot \
  -no-boot-anim \
  -selinux permissive \
  "$@"
