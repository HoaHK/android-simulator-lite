#!/usr/bin/env bash
# Control the VM: start | stop | status | doctor | wipe | install-apk <file> | logcat | uninstall-runtime
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
set -a; . "$ROOT/config.env"; set +a

RUNTIME="${SIM_RUNTIME:-$ROOT/.runtime}"
SDK="$RUNTIME/android-sdk"
export ANDROID_HOME="$SDK" ANDROID_SDK_ROOT="$SDK"
export ANDROID_AVD_HOME="$RUNTIME/avd" ANDROID_USER_HOME="$RUNTIME/.android"
EMULATOR="$SDK/emulator/emulator"
ADB="$SDK/platform-tools/adb"
CMD="${1:-start}"; [ $# -gt 0 ] && shift

need_install() {
  if [ ! -x "$EMULATOR" ] || [ ! -d "$ANDROID_AVD_HOME/$AVD_NAME.avd" ]; then
    echo "Not installed yet. Run first: ./install.sh" >&2; exit 1
  fi
}

case "$CMD" in
  start|wipe)
    need_install
    if "$ADB" devices 2>/dev/null | grep -q "emulator-.*device$"; then
      echo "The VM is already running."; "$ADB" devices; exit 0
    fi
    EXTRA=()
    [ "$CMD" = wipe ] && EXTRA+=(-wipe-data)
    for arg in "$@"; do
      case "$arg" in
        --headless) EXTRA+=(-no-window) ;;
        --cold) EXTRA+=(-no-snapshot-load) ;;
        --gpu-swiftshader) EXTRA+=(-gpu swiftshader_indirect) ;;
        *) echo "Unknown argument: $arg (supported: --headless --cold --gpu-swiftshader)" >&2; exit 2 ;;
      esac
    done
    echo "Starting $AVD_NAME (Android 12, RAM ${RAM_MB}MB, ${CORES} cores)..."
    nohup "$EMULATOR" -avd "$AVD_NAME" -accel on -gpu "$GPU_MODE" \
      -no-boot-anim -netdelay none -netspeed full ${EXTRA[@]+"${EXTRA[@]}"} \
      > "$RUNTIME/emulator.log" 2>&1 &
    echo "Waiting for boot (log: .runtime/emulator.log)..."
    "$ADB" wait-for-device
    for _ in $(seq 1 90); do
      if [ "$("$ADB" shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = 1 ]; then
        echo "Boot complete."; "$ADB" devices; exit 0
      fi
      sleep 2
    done
    echo "Not booted after 3 minutes; see .runtime/emulator.log" >&2; exit 1
    ;;
  stop)
    need_install
    "$ADB" emu kill || echo "No running VM found."
    ;;
  status)
    need_install
    "$ADB" devices
    "$EMULATOR" -list-avds
    ;;
  doctor)
    echo "Runtime: $RUNTIME"
    echo "SDK:     $SDK"
    echo "AVD:     $AVD_NAME (API $API_LEVEL, tag $IMAGE_TAG)"
    [ -x "$RUNTIME/jre/bin/java" ] && "$RUNTIME/jre/bin/java" -version 2>&1 | head -1
    [ -x "$RUNTIME/jre/Contents/Home/bin/java" ] && "$RUNTIME/jre/Contents/Home/bin/java" -version 2>&1 | head -1
    if [ -x "$EMULATOR" ]; then "$EMULATOR" -accel-check || true; "$EMULATOR" -list-avds; else echo "No emulator yet; run ./install.sh"; fi
    if [ -x "$ADB" ]; then "$ADB" devices; fi
    if [ -d "$RUNTIME" ]; then df -h "$RUNTIME" 2>/dev/null | tail -1; else echo "Runtime does not exist yet (not installed)."; fi
    ;;
  install-apk)
    need_install
    [ $# -ge 1 ] || { echo "Usage: ./sim.sh install-apk <file.apk>" >&2; exit 2; }
    "$ADB" wait-for-device
    "$ADB" install -r "$1"
    ;;
  logcat)
    need_install
    exec "$ADB" logcat "$@"
    ;;
  uninstall-runtime)
    # Only delete a runtime directory this script created (it has a marker file)
    if [ ! -f "$RUNTIME/.android-simulator-lite-runtime" ]; then
      echo "Refusing to delete: $RUNTIME does not look like this script's runtime." >&2; exit 1
    fi
    if [ "${1:-}" != "--yes" ]; then
      printf 'Delete all of %s (SDK + VM + data)? [y/N] ' "$RUNTIME"
      read -r ANSWER
      case "$ANSWER" in y|Y|yes|YES) ;; *) echo "Cancelled."; exit 0 ;; esac
    fi
    [ -x "$ADB" ] && "$ADB" emu kill >/dev/null 2>&1 || true
    rm -rf "$RUNTIME"
    echo "Runtime deleted. The script repo is untouched; reinstall with ./install.sh"
    ;;
  *)
    echo "Usage: ./sim.sh start|stop|status|doctor|wipe|install-apk <file>|logcat|uninstall-runtime" >&2
    exit 2
    ;;
esac
