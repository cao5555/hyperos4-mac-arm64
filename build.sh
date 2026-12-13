#!/usr/bin/env bash
# ==============================================================================
# HyperOS 4 on Apple Silicon (macOS ARM64) - All-in-One Automated Build Script
# Downloads all toolchains & HyperOS 4 GSI, applies native Vulkan + Liquid Glass
# patches, packs GPT super + disabled vbmeta, and configures the AVD.
# ==============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

# ---- Download URLs ----
JDK_URL="https://api.adoptium.net/v3/binary/latest/21/ga/mac/aarch64/jdk/hotspot/normal/eclipse"
CMDLINE_TOOLS_URL="https://dl.google.com/android/repository/commandlinetools-mac_arm64-16111833_latest.zip"
PLATFORM_TOOLS_URL="https://dl.google.com/android/repository/platform-tools_r37.0.3-darwin.zip"
ANDROID17_SYSIMG_URL="https://dl.google.com/android/repository/sys-img/android/arm64-v8a-37.0_r06.zip"
HYPEROS4_GSI_URL="https://downloads.sourceforge.net/project/axisgsiupdates/hyperos/HyperOS-17-dada-4.0.0.6.XOCCNXM-14092026-AxisGSI.zip"

log() { printf "\n\033[1;34m==>\033[0m %s\n" "$*"; }
die() { printf "\n\033[1;31mERROR:\033[0m %s\n" "$*" >&2; exit 1; }

download_file() {
  local dest="$1"
  local url="$2"
  if [ -s "$dest" ]; then
    echo "  [skip] Already exists: $dest"
    return 0
  fi
  echo "  [curl] $url -> $dest"
  curl -fL -C - --retry 3 --progress-bar -o "${dest}.part" "$url"
  mv "${dest}.part" "$dest"
}

# ---- 1. Prerequisite Checks ----
log "1/7 Checking prerequisites..."
[ "$(uname -s)" = "Darwin" ] || die "This script requires macOS."
[ "$(uname -m)" = "arm64" ] || die "This script requires Apple Silicon (arm64)."

for cmd in python3 curl unzip tar; do
  command -v "$cmd" >/dev/null 2>&1 || die "Missing required command: $cmd"
done

DEBUGFS=""
E2FSCK=""
for dir in /opt/homebrew/opt/e2fsprogs/sbin /usr/local/opt/e2fsprogs/sbin; do
  if [ -x "$dir/debugfs" ] && [ -x "$dir/e2fsck" ]; then
    DEBUGFS="$dir/debugfs"
    E2FSCK="$dir/e2fsck"
    break
  fi
done
if [ -z "$DEBUGFS" ]; then
  if command -v brew >/dev/null 2>&1; then
    log "Installing e2fsprogs via Homebrew (needed for ext4 image patching)..."
    brew install e2fsprogs
    DEBUGFS="/opt/homebrew/opt/e2fsprogs/sbin/debugfs"
    E2FSCK="/opt/homebrew/opt/e2fsprogs/sbin/e2fsck"
  else
    die "e2fsprogs (debugfs/e2fsck) not found. Please install Homebrew and run: brew install e2fsprogs"
  fi
fi

mkdir -p sdk avd android_user tools images/hyperos4 download work/hyperos4_patch_tmp tmp

# ---- 2. Portable OpenJDK 21 ----
log "2/7 Setting up portable OpenJDK 21 (inside ./tools/jdk)..."
if [ ! -x "tools/jdk/Contents/Home/bin/java" ]; then
  download_file "download/openjdk21.tar.gz" "$JDK_URL"
  rm -rf tools/jdk && mkdir -p tools/jdk
  tar -xzf "download/openjdk21.tar.gz" --strip-components=1 -C tools/jdk
fi

source "$SCRIPT_DIR/env.sh"
java -version

# ---- 3. Android SDK & Android 17 ARM64 Base Image ----
log "3/7 Setting up Android SDK & Android 17 ARM64 base image (inside ./sdk)..."
if [ ! -x "sdk/cmdline-tools/latest/bin/sdkmanager" ]; then
  download_file "download/cmdline-tools.zip" "$CMDLINE_TOOLS_URL"
  rm -rf sdk/cmdline-tools && mkdir -p sdk/cmdline-tools
  unzip -q "download/cmdline-tools.zip" -d sdk/cmdline-tools
  mv sdk/cmdline-tools/cmdline-tools sdk/cmdline-tools/latest
fi

if [ ! -x "sdk/platform-tools/adb" ]; then
  download_file "download/platform-tools_r37.0.3-darwin.zip" "$PLATFORM_TOOLS_URL"
  rm -rf sdk/platform-tools
  unzip -q "download/platform-tools_r37.0.3-darwin.zip" -d sdk/
  cat > sdk/platform-tools/package.xml << 'EOF'
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<ns2:repository xmlns:ns2="http://schemas.android.com/repository/android/common/02" xmlns:ns5="http://schemas.android.com/repository/android/generic/02">
  <license id="android-sdk-license" type="text">Android SDK License</license>
  <localPackage path="platform-tools" obsolete="false">
    <type-details xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" xsi:type="ns5:genericDetailsType"/>
    <revision><major>37</major><minor>0</minor><micro>3</micro></revision>
    <display-name>Android SDK Platform-Tools</display-name>
    <uses-license ref="android-sdk-license"/>
  </localPackage>
</ns2:repository>
EOF
fi

if [ ! -x "sdk/emulator/emulator" ]; then
  log "Installing Android Emulator via sdkmanager..."
  yes | sdkmanager --licenses >/dev/null || true
  sdkmanager "emulator"
fi

BASE_SYSDIR="sdk/system-images/android-37.0/default/arm64-v8a"
if [ ! -f "$BASE_SYSDIR/system.img" ]; then
  download_file "download/arm64-v8a-37.0_r06.zip" "$ANDROID17_SYSIMG_URL"
  rm -rf "$BASE_SYSDIR" && mkdir -p "sdk/system-images/android-37.0/default"
  unzip -q "download/arm64-v8a-37.0_r06.zip" -d "sdk/system-images/android-37.0/default/"
  cat > "$BASE_SYSDIR/package.xml" << 'EOF'
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<ns2:repository xmlns:ns2="http://schemas.android.com/repository/android/common/02" xmlns:ns5="http://schemas.android.com/repository/android/generic/02" xmlns:ns14="http://schemas.android.com/sdk/android/repo/sys-img2/05">
  <license id="android-sdk-license" type="text">Android SDK License</license>
  <localPackage path="system-images;android-37.0;default;arm64-v8a" obsolete="false">
    <type-details xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" xsi:type="ns14:sysImgDetailsType">
      <api-level>37</api-level>
      <extension-level>22</extension-level>
      <base-extension>true</base-extension>
      <tag><id>default</id><display>Default Android System Image</display></tag>
      <abi>arm64-v8a</abi>
    </type-details>
    <revision><major>6</major></revision>
    <display-name>ARM 64 v8a System Image</display-name>
    <uses-license ref="android-sdk-license"/>
  </localPackage>
</ns2:repository>
EOF
fi

# ---- 4. Download HyperOS 4 GSI ----
log "4/7 Downloading & extracting HyperOS 4 GSI (~3.1 GB)..."
HYPEROS_ZIP="download/HyperOS-17-dada-4.0.0.6.XOCCNXM-14092026-AxisGSI.zip"
download_file "$HYPEROS_ZIP" "$HYPEROS4_GSI_URL"

if [ ! -f "images/hyperos4/system.img" ]; then
  unzip -o "$HYPEROS_ZIP" -d images/hyperos4/
fi

# ---- 5. Extract & Patch Base Vendor (FBE fstab + Zygote GL Preload) ----
log "5/7 Extracting and patching base Android 17 vendor partition..."
WORK="work/hyperos4_patch_tmp"
python3 -c '
import struct
with open("sdk/system-images/android-37.0/default/arm64-v8a/system.img", "rb") as f:
    super_off = 4096 * 512
    f.seek(super_off + 4096 * 3)
    hdr = f.read(128)
    descs = [struct.unpack("<III", hdr[80+i*12:80+(i+1)*12]) for i in range(4)]
    tables = f.read(struct.unpack("<I", hdr[44:48])[0])
    poff, pnum, pesz = descs[0]
    eoff, enum, eesz = descs[1]
    for i in range(pnum):
        p = tables[poff+i*pesz:poff+(i+1)*pesz]
        if p[:36].split(b"\x00", 1)[0].decode() == "vendor":
            _, fext, _, _ = struct.unpack("<IIII", p[36:52])
            nsect, _, tdata, _ = struct.unpack("<QIQI", tables[eoff+fext*eesz:eoff+(fext+1)*eesz][:24])
            f.seek(super_off + tdata * 512)
            with open("work/hyperos4_vendor.img", "wb") as out:
                out.write(f.read(nsect * 512))
            print(f"Extracted vendor: {nsect * 512 / 1024 / 1024:.2f} MiB")
            break
'

"$DEBUGFS" -R "dump /etc/fstab.ranchu $WORK/fstab.ranchu" work/hyperos4_vendor.img
"$DEBUGFS" -R "dump /build.prop $WORK/vendor_build.prop" work/hyperos4_vendor.img

python3 -c '
import re
# Strip fileencryption / keydirectory / fsverity so Xiaomi vold boots without hardware keyring
p = "work/hyperos4_patch_tmp/fstab.ranchu"
lines = []
for line in open(p, "r", encoding="utf-8"):
    if "/data" in line and not line.strip().startswith("#"):
        line = re.sub(r",fileencryption=[^,\s]+", "", line)
        line = re.sub(r",keydirectory=[^,\s]+", "", line)
        line = re.sub(r",fsverity", "", line)
    lines.append(line)
open(p, "w", encoding="utf-8").writelines(lines)

# Enable zygote_preload_graphics so HyperOS 4 Liquid Glass SkSL shaders compile in Zygote
vp = "work/hyperos4_patch_tmp/vendor_build.prop"
vs = open(vp, "r", encoding="utf-8").read()
vs = vs.replace("ro.zygote.disable_gl_preload=1", "ro.zygote.disable_gl_preload=0")
open(vp, "w", encoding="utf-8").write(vs)
'

cat > "$WORK/cmds_vendor.txt" << EOF
rm /etc/fstab.ranchu
write $WORK/fstab.ranchu /etc/fstab.ranchu
set_inode_field /etc/fstab.ranchu mode 0100644
set_inode_field /etc/fstab.ranchu uid 0
set_inode_field /etc/fstab.ranchu gid 0
ea_set /etc/fstab.ranchu security.selinux u:object_r:vendor_configs_file:s0\000
rm /build.prop
write $WORK/vendor_build.prop /build.prop
set_inode_field /build.prop mode 0100644
set_inode_field /build.prop uid 0
set_inode_field /build.prop gid 0
ea_set /build.prop security.selinux u:object_r:vendor_file:s0\000
EOF
"$DEBUGFS" -w -f "$WORK/cmds_vendor.txt" work/hyperos4_vendor.img
"$E2FSCK" -fy work/hyperos4_vendor.img || true

# ---- 6. Patch HyperOS 4 system.img (Vulkan + Liquid Glass 4-Byte Patch) ----
log "6/7 Applying persistent Vulkan & Liquid Glass patches to images/hyperos4/system.img..."
"$DEBUGFS" -R "dump /system/build.prop $WORK/system_build.prop" images/hyperos4/system.img
"$DEBUGFS" -R "dump /system/lib64/libhwui.so $WORK/libhwui.so" images/hyperos4/system.img

python3 -c '
import struct

# 1. Switch HyperOS 4 Flutter launcher to impellervulkan & enable 64-bit mediaserver
sp = "work/hyperos4_patch_tmp/system_build.prop"
s = open(sp, "r", encoding="utf-8", errors="replace").read()
if "debug.flutter.renderer=impelleropengl" in s:
    s = s.replace("debug.flutter.renderer=impelleropengl", "debug.flutter.renderer=impellervulkan")
elif "debug.flutter.renderer=" not in s:
    s += "\ndebug.flutter.renderer=impellervulkan\n"
if "ro.mediaserver.64b.enable=" in s:
    s = s.replace("ro.mediaserver.64b.enable=false", "ro.mediaserver.64b.enable=true")
else:
    s += "\nro.mediaserver.64b.enable=true\n"
open(sp, "w", encoding="utf-8").write(s)

# 2. Patch zygote_preload_graphics in libhwui.so (0x9eb848 -> b 0x9eb870)
# Skips opening Vulkan/EGL emulator pipe FDs in Zygote while still compiling all
# 10 Xiaomi Liquid Glass SkSL shaders in pure CPU RAM (fork-safe).
lp = "work/hyperos4_patch_tmp/libhwui.so"
data = bytearray(open(lp, "rb").read())
cur = struct.unpack_from("<I", data, 0x9eb848)[0]
if cur == 0x97ffa691:
    struct.pack_into("<I", data, 0x9eb848, 0x1400000a)
    open(lp, "wb").write(data)
    print("Patched libhwui.so zygote_preload_graphics @ 0x9eb848 -> b 0x9eb870")
elif cur == 0x1400000a:
    print("libhwui.so already patched at 0x9eb848")
else:
    raise RuntimeError(f"Unexpected instruction at 0x9eb848: 0x{cur:08x}")
'

cat > "$WORK/cmds_system.txt" << EOF
rm /system/etc/permissions/android.hardware.ethernet.xml
write patches/android.hardware.ethernet.xml /system/etc/permissions/android.hardware.ethernet.xml
set_inode_field /system/etc/permissions/android.hardware.ethernet.xml mode 0100644
set_inode_field /system/etc/permissions/android.hardware.ethernet.xml uid 0
set_inode_field /system/etc/permissions/android.hardware.ethernet.xml gid 0
ea_set /system/etc/permissions/android.hardware.ethernet.xml security.selinux u:object_r:system_file:s0\000
rm /system/etc/init/hyperos4_emu_fix.rc
write patches/hyperos4_emu_fix.rc /system/etc/init/hyperos4_emu_fix.rc
set_inode_field /system/etc/init/hyperos4_emu_fix.rc mode 0100644
set_inode_field /system/etc/init/hyperos4_emu_fix.rc uid 0
set_inode_field /system/etc/init/hyperos4_emu_fix.rc gid 0
ea_set /system/etc/init/hyperos4_emu_fix.rc security.selinux u:object_r:system_file:s0\000
rm /system/build.prop
write $WORK/system_build.prop /system/build.prop
set_inode_field /system/build.prop mode 0100644
set_inode_field /system/build.prop uid 0
set_inode_field /system/build.prop gid 0
ea_set /system/build.prop security.selinux u:object_r:system_file:s0\000
rm /system/lib64/libhwui.so
write $WORK/libhwui.so /system/lib64/libhwui.so
set_inode_field /system/lib64/libhwui.so mode 0100644
set_inode_field /system/lib64/libhwui.so uid 0
set_inode_field /system/lib64/libhwui.so gid 0
ea_set /system/lib64/libhwui.so security.selinux u:object_r:system_lib_file:s0\000
EOF
"$DEBUGFS" -w -f "$WORK/cmds_system.txt" images/hyperos4/system.img
"$E2FSCK" -fy images/hyperos4/system.img || true

# ---- 7. Build GPT super + disabled vbmeta & Create AVD ----
log "7/7 Packing GPT super image and configuring HyperOS 4 AVD..."
python3 build_hyperos4_img.py

mkdir -p sdk/system-images/hyperos-4/default
ln -sfn "$SCRIPT_DIR/images/hyperos4_sysdir" sdk/system-images/hyperos-4/default/arm64-v8a

HOST_CORES=$(sysctl -n hw.ncpu)
VM_CORES=$(( HOST_CORES > 8 ? 8 : (HOST_CORES > 4 ? HOST_CORES - 2 : 4) ))
HOST_RAM_GB=$(( $(sysctl -n hw.memsize) / 1024 / 1024 / 1024 ))
VM_RAM_MB=$(( HOST_RAM_GB >= 16 ? 8192 : 6144 ))

mkdir -p avd/hyperos4_test.avd
cat > avd/hyperos4_test.ini << EOF
avd.ini.encoding=UTF-8
path=$SCRIPT_DIR/avd/hyperos4_test.avd
path.rel=avd/hyperos4_test.avd
target=android-37.0
EOF

cat > avd/hyperos4_test.avd/config.ini << EOF
AvdId=hyperos4_test
abi.type=arm64-v8a
avd.ini.displayname=HyperOS 4 (Apple Silicon)
avd.ini.encoding=UTF-8
disk.dataPartition.size=32G
fastboot.chosenSnapshotFile=
fastboot.forceChosenSnapshotBoot=no
fastboot.forceColdBoot=yes
fastboot.forceFastBoot=no
hw.accelerometer=yes
hw.arc=false
hw.audioInput=no
hw.audioOutput=yes
hw.battery=yes
hw.camera.back=none
hw.camera.front=none
hw.cpu.arch=arm64
hw.cpu.ncore=$VM_CORES
hw.dPad=no
hw.device.name=pixel_7
hw.gps=yes
hw.gpu.enabled=yes
hw.gpu.mode=host
hw.initialOrientation=Portrait
hw.keyboard=yes
hw.lcd.density=420
hw.lcd.height=2400
hw.lcd.width=1080
hw.mainKeys=no
hw.ramSize=$VM_RAM_MB
hw.sdCard=yes
hw.sensors.orientation=yes
hw.sensors.proximity=yes
hw.trackBall=no
image.sysdir.1=system-images/hyperos-4/default/arm64-v8a/
runtime.network.latency=none
runtime.network.speed=full
showDeviceFrame=no
skin.dynamic=yes
tag.display=Default Android System Image
tag.id=default
vm.heapSize=768
EOF

chmod +x env.sh start_hyperos4.sh post_boot_setup.sh build.sh

log "Build complete! (${VM_CORES} vCPUs, ${VM_RAM_MB} MB RAM, 120Hz Native Vulkan + Liquid Glass)"
echo "Next steps:"
echo "  1. Start VM:          ./start_hyperos4.sh"
echo "  2. In a 2nd terminal: ./post_boot_setup.sh   (connects Wi-Fi, locks 120Hz, AOT compiles core UI)"
