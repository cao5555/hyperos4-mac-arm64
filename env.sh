#!/usr/bin/env bash
# Keep all Android SDK, AVD disks, user configs, and temp files strictly inside this project directory
# (e.g., on an external APFS SSD, zero writes to internal SSD).

if [ -n "${BASH_SOURCE[0]:-}" ]; then
  _ENV_SCRIPT="${BASH_SOURCE[0]}"
elif [ -n "${ZSH_VERSION:-}" ]; then
  _ENV_SCRIPT="${(%):-%x}"
else
  _ENV_SCRIPT="$0"
fi

export WORKSPACE_ROOT="$(cd "$(dirname "$_ENV_SCRIPT")" && pwd)"

export ANDROID_HOME="$WORKSPACE_ROOT/sdk"
export ANDROID_SDK_ROOT="$WORKSPACE_ROOT/sdk"
export ANDROID_USER_HOME="$WORKSPACE_ROOT/android_user"
export ANDROID_AVD_HOME="$WORKSPACE_ROOT/avd"
export TMPDIR="$WORKSPACE_ROOT/tmp"

if [ -d "$WORKSPACE_ROOT/tools/jdk/Contents/Home" ]; then
  export JAVA_HOME="$WORKSPACE_ROOT/tools/jdk/Contents/Home"
elif [ -d "/opt/homebrew/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home" ]; then
  export JAVA_HOME="/opt/homebrew/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home"
elif [ -d "/opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home" ]; then
  export JAVA_HOME="/opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home"
fi

export PATH="${JAVA_HOME:+$JAVA_HOME/bin:}$ANDROID_HOME/cmdline-tools/latest/bin:$ANDROID_HOME/emulator:$ANDROID_HOME/platform-tools:$WORKSPACE_ROOT/tools/bin:/opt/homebrew/opt/e2fsprogs/sbin:/opt/homebrew/opt/e2fsprogs/bin:$PATH"
