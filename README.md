# HyperOS 4 on Apple Silicon (macOS ARM64)

Build and run **Xiaomi HyperOS 4 (`OS4.0.0.6.XOCCNXM`, Android 17)** at **120Hz** with **full native Vulkan → Apple Metal acceleration** and **native Liquid Glass (real-time Gaussian blur + specular rim-lit glass)** on Apple Silicon Macs (M-series).

All SDKs, portable OpenJDK, system images, and virtual disks are self-contained inside the project directory.

---

## Features

- **120Hz Full Native Vulkan → Metal Pipeline**:
  - Uses `-feature GuestAngle` + `-vsync-rate 120` to eliminate the deprecated macOS OpenGL host translator deadlock (`glWaitSync` / `QEMU2 main loop` hang).
  - Switches all three rendering layers to native Vulkan (`debug.hwui.renderer=skiavk`, `debug.renderengine.backend=skiavkthreaded`, `debug.flutter.renderer=impellervulkan`), bypassing ANGLE translation overhead completely for **~1ms GPU frame times**.
- **True Native HyperOS 4 Liquid Glass (Control Center, Notification Shade & Launcher)**:
  - Root-caused the `SystemUI` `MiBlurBlendCustom::onMakeCustom` `SIGSEGV` (`fault addr 0x48`): Xiaomi compiles all 10 Liquid Glass SkSL shaders inside `zygote_preload_graphics()`, which Android Emulator disables via `ro.zygote.disable_gl_preload=1` (because opening EGL/Vulkan pipe FDs in Zygote breaks `fork()`).
  - Re-enables `ro.zygote.disable_gl_preload=0` in `vendor/build.prop` and applies a surgical **4-byte ARM64 branch patch** (`0x9eb848 -> b 0x9eb870`) in `libhwui.so` so Zygote skips opening emulator pipe FDs while precompiling all 10 Liquid Glass SkSL shaders in pure CPU memory.
  - Result: full native real-time Gaussian blur, translucent chromatic tinting, and glowing specular borders on Control Center, Notification Shade, and Flutter Launcher folders with **0 crashes**.
- **Clean Xiaomi FBE Boot Without Breaking `IVold`**:
  - Preserves Xiaomi's original `vold`/`vdc` binaries (required by HyperOS 4's `StorageManagerService`) and strips `fileencryption`/`keydirectory`/`fsverity` from `/vendor/etc/fstab.ranchu`.
- **Working Wi-Fi, Bluetooth, Settings & About Device**:
  - Auto-connects `AndroidWifi`, enables Bluetooth via `bt_vhci_forwarder` (`State: ON` on cold boot), and opens Settings / My Device cleanly.
- **AOT `speed` Compilation**:
  - `post_boot_setup.sh` AOT-compiles core HyperOS 4 UI packages (`com.miui.home`, `com.android.systemui`, `com.android.settings`, `com.miui.gallery`, `com.miui.calculator`) for instant responsiveness.

---

## Measured Performance (Apple M6, Settings Scroll Benchmark)

| Metric | 60Hz `skiagl` (via ANGLE) | 120Hz Native Vulkan (`skiavk` + `skiavkthreaded`) | Improvement |
| :--- | :---: | :---: | :---: |
| Refresh Rate | `60.00 Hz` | **`120.00 Hz`** | **2× FPS** |
| Janky Frames | `0.45%` | **`0.23%`** (1 / 426 frames) | **2× fewer** |
| 50th / 90th Frame Time | `17ms` / `19ms` | **`5ms` / `5ms`** | **3.4×–3.8× faster** |
| 50th / 90th GPU Time | `14ms` / `17ms` | **`1ms` / `1ms`** | **14×–17× faster** |

---

## Prerequisites

- **Hardware**: Apple Silicon Mac (M1 / M2 / M3 / M4 / M5 / M6, `arm64`)
- **OS**: macOS with Hypervisor.framework and Metal
- **Storage**: **30 GB+ free space** (APFS volume strongly recommended)
- **Tools**:
  - `Homebrew` + `e2fsprogs` (`debugfs` and `e2fsck`; `build.sh` auto-detects or installs via `brew install e2fsprogs`)
  - Built-in macOS `python3`, `curl`, `unzip`, `tar`
- **Network**: Access to Google Android SDK repository, Adoptium, and SourceForge (set `HTTP_PROXY` / `HTTPS_PROXY` if needed)

---

## Tested Host Machine

| Component | Specification |
| :--- | :--- |
| **Host Model** | Mac mini (`Mac18,5`, Apple M6, 12-core CPU) |
| **Host RAM** | 16 GB Unified Memory |
| **Host Display** | 2560×1440 @ 144Hz |
| **Host OS** | macOS 27.3 (`arm64`) |
| **Storage** | External APFS SSD (1 TB) |
| **VM Allocation** | 8 vCPUs / 8 GB RAM / 32 GB virtual userdata / 1080×2400 @ 420 dpi @ 120Hz |

---

## Quick Start

### 1. Clone the repository

```bash
git clone https://github.com/cao5555/hyperos4-mac-arm64.git
cd hyperos4-mac-arm64
```

### 2. Download, patch, and build the HyperOS 4 image

```bash
chmod +x build.sh
./build.sh
```

`build.sh` automatically:
1. Downloads portable OpenJDK 21, Android Command-line Tools, Platform-Tools, Android Emulator, and the Android 17 ARM64 base image into `./sdk/` and `./tools/`.
2. Downloads the HyperOS 4 GSI (AxisGSI `dada` `4.0.0.6.XOCCNXM`) into `./download/`.
3. Patches base `vendor` (`fstab.ranchu` FBE strip + `ro.zygote.disable_gl_preload=0`) and HyperOS 4 `system.img` (`android.hardware.ethernet.xml`, `hyperos4_emu_fix.rc`, `impellervulkan`, and the 4-byte Liquid Glass Zygote patch in `libhwui.so`).
4. Packs a disabled-AVB `vbmeta` and GPT `super` dynamic partition image, and generates the AVD configuration.

### 3. Launch the HyperOS 4 VM

```bash
./start_hyperos4.sh
```

### 4. First-boot optimization (Wi-Fi, 120Hz lock, AOT compilation)

Once HyperOS 4 boots to the lock screen / home screen, run in a second terminal:

```bash
./post_boot_setup.sh
```

---

## Architecture & Files

| File | Description |
| :--- | :--- |
| [build.sh](build.sh) | End-to-end CLI downloader, vendor/system ext4 patcher, super builder, and AVD configurator |
| [env.sh](env.sh) | Isolates Android SDK, AVD, portable JDK, and temp directories inside the workspace |
| [build_hyperos4_img.py](build_hyperos4_img.py) | Pure-Python builder for disabled `vbmeta` and GPT `super` (`system` + `system_dlkm` + `vendor`) |
| [patches/android.hardware.ethernet.xml](patches/android.hardware.ethernet.xml) | Declares Ethernet feature for emulator networking compatibility |
| [patches/hyperos4_emu_fix.rc](patches/hyperos4_emu_fix.rc) | Init script enforcing native Vulkan (`skiavk`/`skiavkthreaded`/`impellervulkan`), Liquid Glass blur properties, and Bluetooth `bt_vhci_forwarder` |
| [start_hyperos4.sh](start_hyperos4.sh) | Launches the HyperOS 4 AVD with HVF + Vulkan/Metal (`-feature GuestAngle`) at 120Hz |
| [post_boot_setup.sh](post_boot_setup.sh) | Post-boot script connecting Wi-Fi, locking 120Hz, tuning animations, and AOT-compiling core UI apps |

---

## Known Limitations

- **Camera & Microphone**: Disabled by default (`hw.camera.*=none`, `hw.audioInput=no`).
- **Physical Bluetooth Peripherals**: Uses Android Emulator's virtual RootCanal Bluetooth controller (Bluetooth toggle, stack, and app permissions work). macOS does not allow exclusive passthrough of the built-in Apple Bluetooth chip.
- **Strict Integrity / Anti-Cheat Apps**: Banking apps or games requiring hardware-backed TEE / StrongBox attestation may refuse to run.

---

## Credits & Disclaimer

- HyperOS 4 GSI image is sourced from the community **Axis GSI Updates** project, for educational and research purposes only.
- Not affiliated with Xiaomi or Google.

---

> *Built with Antigravity (Gemini 4 Neon)*
