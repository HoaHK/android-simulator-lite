#!/usr/bin/env bash
# Install the own-VM (level 2, Genymotion-style) on macOS/Linux:
#   QEMU + Android 12L FOSS image + the simctl manager.
#   No Android Studio/SDK/sdkmanager, nothing downloaded from Google.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
NO_START=0; DRY_RUN=0; UNINSTALL=0; YES=0
for arg in "$@"; do
  case "$arg" in
    --no-start) NO_START=1 ;;
    --dry-run) DRY_RUN=1 ;;
    --uninstall) UNINSTALL=1 ;;
    --yes) YES=1 ;;
    *) echo "Unknown argument: $arg" >&2; exit 2 ;;
  esac
done

if [ "$UNINSTALL" = 1 ]; then
  RUNTIME="$ROOT/.runtime-own"
  if [ ! -d "$RUNTIME" ]; then echo "Nothing to uninstall: $RUNTIME does not exist."; exit 0; fi
  if [ ! -f "$RUNTIME/.android-simulator-lite-own-runtime" ]; then
    echo "Refusing to delete $RUNTIME: no Android Simulator Lite marker file." >&2; exit 1
  fi
  if [ "$YES" != 1 ]; then
    printf "Delete all VMs, the Android image and runtime in %s ? [y/N] " "$RUNTIME"
    read -r answer
    case "$answer" in y|Y|yes|YES) ;; *) echo "Cancelled."; exit 0 ;; esac
  fi
  pkill -f "$RUNTIME/qemu" 2>/dev/null || true
  rm -rf "$RUNTIME"
  echo "Uninstalled. The repo folder itself was kept; delete it manually if you want it gone too."
  echo "System QEMU (brew/apt) was left installed; remove it with your package manager if unused."
  exit 0
fi

if [ "$DRY_RUN" = 1 ]; then
  python3 "$ROOT/engine/simctl.py" install --dry-run
  echo "[DRY-RUN] QEMU: use the system one (macOS: brew install qemu; Linux: apt install qemu-system-x86 qemu-utils)"
  exit 0
fi

if ! command -v qemu-system-x86_64 >/dev/null 2>&1; then
  echo "QEMU not found. Install it first:"
  case "$(uname -s)" in
    Darwin) echo "  brew install qemu" ;;
    Linux)  echo "  sudo apt install qemu-system-x86 qemu-utils   (or your distro equivalent)" ;;
  esac
  echo "A QEMU bundled with the installer is P2 work (project channel)."
  exit 1
fi

python3 "$ROOT/engine/simctl.py" install
python3 "$ROOT/engine/simctl.py" doctor

NAME="$(python3 -c "import json;print(json.load(open('$ROOT/manifest.json'))['profile']['name'])")"
echo
echo "First boot to install Android:  python3 engine/simctl.py start $NAME --install"
echo "After installing, shut down, then: python3 engine/simctl.py start $NAME --mark-installed"

if [ "$NO_START" != 1 ]; then
  exec python3 "$ROOT/engine/simctl.py" start "$NAME" --install
fi
