#!/usr/bin/env bash
# Install Android Simulator Lite (macOS / Linux):
#   portable JRE 17 (if no Java 17+ yet) + Android cmdline-tools
#   + emulator/platform-tools + Android 12 AOSP system image (no Google Services)
#   + a lightweight VM. Everything lives in .runtime/ next to the script (portable).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
set -a; . "$ROOT/config.env"; set +a

YES=0; NO_START=0; DRY_RUN=0; RECREATE=0
RUNTIME="$ROOT/.runtime"
while [ $# -gt 0 ]; do
  case "$1" in
    --yes|-y) YES=1 ;;
    --no-start) NO_START=1 ;;
    --dry-run) DRY_RUN=1 ;;
    --recreate) RECREATE=1 ;;
    --install-dir) RUNTIME="$2"; shift ;;
    -h|--help)
      echo "Usage: ./install.sh [--yes] [--no-start] [--recreate] [--install-dir <dir>] [--dry-run]"
      echo "  --yes         Accept the Android SDK licenses without asking"
      echo "  --no-start    Do not start the VM after installing"
      echo "  --recreate    Recreate the VM (deletes the old VM data)"
      exit 0 ;;
    *) echo "Unknown argument: $1" >&2; exit 2 ;;
  esac
  shift
done

OS="$(uname -s)"; ARCH="$(uname -m)"
case "$OS/$ARCH" in
  Darwin/arm64)  PLATFORM=mac;   CMDLINE_SUFFIX=mac_arm64;  ABI=arm64-v8a; JRE_OS=mac;   JRE_ARCH=aarch64 ;;
  Darwin/x86_64) PLATFORM=mac;   CMDLINE_SUFFIX=mac_x86_64; ABI=x86_64;    JRE_OS=mac;   JRE_ARCH=x64 ;;
  Linux/x86_64)  PLATFORM=linux; CMDLINE_SUFFIX=linux;      ABI=x86_64;    JRE_OS=linux; JRE_ARCH=x64 ;;
  Linux/aarch64|Linux/arm64)
                 PLATFORM=linux; CMDLINE_SUFFIX=linux;      ABI=arm64-v8a; JRE_OS=linux; JRE_ARCH=aarch64 ;;
  *) echo "Unsupported platform: $OS/$ARCH" >&2; exit 1 ;;
esac

SDK="$RUNTIME/android-sdk"
JRE_DIR="$RUNTIME/jre"
AVD_HOME="$RUNTIME/avd"
IMAGE_PACKAGE="system-images;android-${API_LEVEL};${IMAGE_TAG};${ABI}"
CMDLINE_URL="https://dl.google.com/android/repository/commandlinetools-${CMDLINE_SUFFIX}-${CMDLINE_TOOLS_BUILD}_latest.zip"
JRE_URL="https://api.adoptium.net/v3/binary/latest/${JAVA_VERSION}/ga/${JRE_OS}/${JRE_ARCH}/jre/hotspot/normal/eclipse"

say() { printf '\n==> %s\n' "$*"; }

if [ "$DRY_RUN" = 1 ]; then
  cat <<EOF
[DRY-RUN] Platform: $OS/$ARCH -> system image $IMAGE_PACKAGE
[DRY-RUN] Install directory (portable): $RUNTIME
[DRY-RUN] 1. Portable JRE ${JAVA_VERSION} from Adoptium (if no Java ${JAVA_VERSION}+ yet): $JRE_URL
[DRY-RUN] 2. Android cmdline-tools build ${CMDLINE_TOOLS_BUILD}: $CMDLINE_URL
[DRY-RUN] 3. sdkmanager installs: platform-tools, emulator, $IMAGE_PACKAGE
[DRY-RUN] 4. Create VM $AVD_NAME: RAM ${RAM_MB}MB, ${CORES} cores, data ${DATA_GB}GB, ${DISPLAY_WIDTH}x${DISPLAY_HEIGHT}@${DISPLAY_DENSITY}dpi, GPU $GPU_MODE
[DRY-RUN] 5. Check virtualization (HVF on macOS / KVM on Linux) with emulator -accel-check
[DRY-RUN] Nothing will be downloaded or written.
EOF
  exit 0
fi

case "$RUNTIME" in
  *" "*) echo "WARNING: the install path contains spaces ($RUNTIME). Android emulator sometimes fails with spaced paths - clone the repo into a path without spaces." ;;
esac
mkdir -p "$RUNTIME" "$SDK" "$AVD_HOME" "$RUNTIME/.android" "$RUNTIME/downloads"
touch "$RUNTIME/.android-simulator-lite-runtime"
export ANDROID_HOME="$SDK" ANDROID_SDK_ROOT="$SDK"
export ANDROID_AVD_HOME="$AVD_HOME" ANDROID_USER_HOME="$RUNTIME/.android"

# --- Check virtualization (warn only, never modify the system) ---
say "Checking virtualization"
if [ "$PLATFORM" = linux ]; then
  if [ -e /dev/kvm ] && [ -w /dev/kvm ]; then
    echo "KVM is ready (/dev/kvm)."
  else
    echo "WARNING: no writable /dev/kvm. Enable VT-x/AMD-V in BIOS and grant KVM access,"
    echo "         otherwise the VM will be very slow or will not run at all."
  fi
else
  if [ "$(sysctl -n kern.hv_support 2>/dev/null || echo 0)" = 1 ]; then
    echo "Hypervisor.Framework is ready."
  else
    echo "WARNING: this machine does not report Hypervisor.Framework support."
  fi
fi

# --- Free disk space ---
FREE_KB="$(df -Pk "$RUNTIME" | awk 'NR==2 {print $4}')"
if [ "${FREE_KB:-0}" -lt 8388608 ]; then
  echo "WARNING: under 8GB free on this drive. Keep at least 10GB free."
fi

download() { # url, destination file
  if command -v curl >/dev/null 2>&1; then
    curl -fL --retry 3 --progress-bar -o "$2.part" "$1"
  else
    wget -O "$2.part" "$1"
  fi
  mv "$2.part" "$2"
}

extract_zip() { # zip, destination directory
  mkdir -p "$2"
  if command -v unzip >/dev/null 2>&1; then
    unzip -q -o "$1" -d "$2"
  elif command -v python3 >/dev/null 2>&1; then
    python3 -m zipfile -e "$1" "$2"
  else
    echo "unzip or python3 is required to extract archives." >&2; exit 1
  fi
}

java_major() { # java path -> major version, empty if unreadable
  "$1" -version 2>&1 | head -1 | sed -E 's/.*version "([0-9]+).*/\1/'
}

# --- Java 17+: use the installed one if present, else download a portable JRE ---
JAVA_BIN=""
if [ -x "$JRE_DIR/bin/java" ]; then
  JAVA_BIN="$JRE_DIR/bin/java"; export JAVA_HOME="$JRE_DIR"
elif command -v java >/dev/null 2>&1 && [ "$(java_major java || echo 0)" -ge "$JAVA_VERSION" ] 2>/dev/null; then
  JAVA_BIN="$(command -v java)"
  echo "Using the Java already installed: $JAVA_BIN"
else
  say "Downloading portable JRE ${JAVA_VERSION} (Adoptium Temurin)"
  download "$JRE_URL" "$RUNTIME/downloads/jre.tar.gz"
  mkdir -p "$JRE_DIR"
  tar -xzf "$RUNTIME/downloads/jre.tar.gz" -C "$JRE_DIR" --strip-components=1
  # The macOS build lives in Contents/Home
  if [ ! -x "$JRE_DIR/bin/java" ] && [ -x "$JRE_DIR/Contents/Home/bin/java" ]; then
    JAVA_HOME="$JRE_DIR/Contents/Home"
  else
    JAVA_HOME="$JRE_DIR"
  fi
  export JAVA_HOME
  JAVA_BIN="$JAVA_HOME/bin/java"
fi
export PATH="$(dirname "$JAVA_BIN"):$PATH"
"$JAVA_BIN" -version

# --- Android cmdline-tools ---
SDKMANAGER="$SDK/cmdline-tools/latest/bin/sdkmanager"
AVDMANAGER="$SDK/cmdline-tools/latest/bin/avdmanager"
if [ ! -x "$SDKMANAGER" ]; then
  say "Downloading Android cmdline-tools (build $CMDLINE_TOOLS_BUILD)"
  download "$CMDLINE_URL" "$RUNTIME/downloads/cmdline-tools.zip"
  rm -rf "$RUNTIME/downloads/cmdline-extract"
  extract_zip "$RUNTIME/downloads/cmdline-tools.zip" "$RUNTIME/downloads/cmdline-extract"
  mkdir -p "$SDK/cmdline-tools"
  rm -rf "$SDK/cmdline-tools/latest"
  mv "$RUNTIME/downloads/cmdline-extract/cmdline-tools" "$SDK/cmdline-tools/latest"
  chmod +x "$SDK/cmdline-tools/latest/bin/"* || true
fi

# --- Licenses: only accept with the user's consent ---
if [ "$YES" != 1 ]; then
  printf '\nThis script will download the Android SDK/emulator/system image from Google.\n'
  printf 'You must accept the Android SDK License to continue. Accept? [y/N] '
  read -r ANSWER
  case "$ANSWER" in y|Y|yes|YES) ;; *) echo "Stopped. Rerun and accept the license to install."; exit 1 ;; esac
fi
say "Accepting licenses and installing packages (platform-tools, emulator, Android ${API_LEVEL} ${IMAGE_TAG}/${ABI})"
yes | "$SDKMANAGER" --sdk_root="$SDK" --licenses >/dev/null || true
"$SDKMANAGER" --sdk_root="$SDK" "platform-tools" "emulator" "$IMAGE_PACKAGE"

# --- Create the VM ---
if [ -d "$AVD_HOME/$AVD_NAME.avd" ] && [ "$RECREATE" != 1 ]; then
  echo "VM $AVD_NAME already exists, keeping its data (use --recreate to rebuild it)."
else
  say "Creating VM $AVD_NAME"
  echo "no" | "$AVDMANAGER" create avd --force --name "$AVD_NAME" --package "$IMAGE_PACKAGE"
fi

# --- Apply the lightweight config to config.ini ---
CONFIG="$AVD_HOME/$AVD_NAME.avd/config.ini"
set_config() { # key, value
  grep -v "^$1=" "$CONFIG" > "$CONFIG.tmp" || true
  echo "$1=$2" >> "$CONFIG.tmp"
  mv "$CONFIG.tmp" "$CONFIG"
}
set_config "PlayStore.enabled" "no"
set_config "hw.ramSize" "$RAM_MB"
set_config "vm.heapSize" "$HEAP_MB"
set_config "hw.cpu.ncore" "$CORES"
set_config "disk.dataPartition.size" "${DATA_GB}G"
set_config "sdcard.size" "${SDCARD_MB}M"
set_config "hw.lcd.width" "$DISPLAY_WIDTH"
set_config "hw.lcd.height" "$DISPLAY_HEIGHT"
set_config "hw.lcd.density" "$DISPLAY_DENSITY"
set_config "hw.gpu.enabled" "yes"
set_config "hw.gpu.mode" "$GPU_MODE"
set_config "hw.keyboard" "yes"
set_config "hw.audioInput" "no"
set_config "hw.camera.back" "none"
set_config "hw.camera.front" "none"
set_config "hw.accelerometer" "no"
set_config "hw.gps" "no"
set_config "fastboot.forceFastBoot" "yes"

say "Checking virtualization acceleration"
"$SDK/emulator/emulator" -accel-check || \
  echo "WARNING: accel-check failed. The VM may be slow; check VT-x/AMD-V + KVM/HVF."

say "Install done. VM: $AVD_NAME (Android 12/API $API_LEVEL, $IMAGE_TAG, $ABI, RAM ${RAM_MB}MB)"
echo "Start VM:    ./sim.sh start"
echo "Stop VM:     ./sim.sh stop"
echo "Check:       ./sim.sh doctor"
echo "Install APK: ./sim.sh install-apk <file.apk>"

if [ "$NO_START" != 1 ]; then
  exec "$ROOT/sim.sh" start
fi
