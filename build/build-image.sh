#!/usr/bin/env bash
# build-image.sh — P2b: build our own minimal Android 12 image from a
# Bliss OS / android-generic fork, `vanilla` variant (owner decision
# 2026-12-30). Runs on the future Linux build server ONLY: a full sync is
# ~170GB and the build needs ~350GB disk / 16GB+ RAM. See docs/P2B-PLAN.md.
#
# Verified build facts (2026-12-30, official sources):
#   - Manifest: https://github.com/BlissRoms-x86/manifest.git, branch
#     arcadia-x86; its default.xml pins AOSP android-12.1.0_r22 (12L).
#   - BLISS_BUILD_VARIANT=vanilla is the upstream default; foss adds
#     microG + extra apps (vendor/foss/update.sh), gapps adds MindTheGapps.
#   - lunch bliss_x86_64-userdebug; `make iso_img` (manifest README) /
#     `make blissify iso_img` (docs.blissos.org 15.x page).
#   - Host: Ubuntu LTS (docs say NOT 24.04: libncurses5 unavailable;
#     manifest README instead documents libncurses6->5 symlinks on
#     24.04+), 16 cores preferred, 16GB RAM (32GB in a VM), 350GB disk.
# Sources: https://docs.blissos.org/development/build-bliss-os-15.x/ and
# https://github.com/BlissRoms-x86/manifest (arcadia-x86 README/default.xml).
#
# Usage:
#   build/build-image.sh [--dry-run] [--workdir DIR] [--jobs N]
#                        [--skip-sync] [--preflight-only]
# Env overrides: IMAGE_WORKDIR, IMAGE_JOBS, MANIFEST_URL, MANIFEST_BRANCH.
set -euo pipefail

MANIFEST_URL="${MANIFEST_URL:-https://github.com/BlissRoms-x86/manifest.git}"
MANIFEST_BRANCH="${MANIFEST_BRANCH:-arcadia-x86}"
WORKDIR="${IMAGE_WORKDIR:-$HOME/android-simulator-lite-image}"
JOBS="${IMAGE_JOBS:-$(nproc 2>/dev/null || echo 4)}"
DRY_RUN=0; SKIP_SYNC=0; PREFLIGHT_ONLY=0
MIN_DISK_GB=350; MIN_RAM_GB=16

while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) DRY_RUN=1 ;;
    --skip-sync) SKIP_SYNC=1 ;;
    --preflight-only) PREFLIGHT_ONLY=1 ;;
    --workdir) WORKDIR="$2"; shift ;;
    --jobs) JOBS="$2"; shift ;;
    -h|--help) grep '^#' "$0" | head -30; exit 0 ;;
    *) echo "ERROR: unknown argument: $1" >&2; exit 2 ;;
  esac
  shift
done

say() { printf '%s\n' "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
run() {
  if [ "$DRY_RUN" = 1 ]; then say "[dry-run] $*"; else say "+ $*"; "$@"; fi
}

# --- Preflight: fail early with a clear reason, never half-sync 350GB ---
preflight() {
  say "== Preflight =="
  [ "$(uname -s)" = "Linux" ] || die "build server must be Linux (got $(uname -s))"
  if [ -r /etc/os-release ]; then
    # shellcheck disable=SC1091
    . /etc/os-release
    say "OS: ${PRETTY_NAME:-unknown}"
    if [ "${ID:-}" = "ubuntu" ] && [ "${VERSION_ID:-}" = "24.04" ]; then
      say "WARNING: Ubuntu 24.04 removed libncurses5. Upstream docs say use"
      say "         an older LTS; the manifest README documents libncurses6->5"
      say "         symlinks as a workaround. Prefer 22.04 LTS."
    fi
  fi
  local disk_gb ram_gb
  disk_gb=$(df -Pk "$(dirname "$WORKDIR")" 2>/dev/null | awk 'NR==2 {printf "%d", $4/1024/1024}')
  ram_gb=$(awk '/MemTotal/ {printf "%d", $2/1024/1024}' /proc/meminfo 2>/dev/null || echo 0)
  say "Free disk near $WORKDIR: ${disk_gb:-?}GB (need >= ${MIN_DISK_GB}GB)"
  say "RAM: ${ram_gb}GB (need >= ${MIN_RAM_GB}GB, 32GB if this is a VM)"
  say "Cores: $(nproc 2>/dev/null || echo '?') (16+ preferred; fewer just means slower)"
  if [ "$DRY_RUN" = 0 ]; then
    [ "${disk_gb:-0}" -ge "$MIN_DISK_GB" ] || die "not enough free disk: ${disk_gb}GB < ${MIN_DISK_GB}GB"
    [ "${ram_gb:-0}" -ge "$MIN_RAM_GB" ] || die "not enough RAM: ${ram_gb}GB < ${MIN_RAM_GB}GB"
  fi
  local missing=""
  for tool in git curl python3 make gcc java; do
    command -v "$tool" >/dev/null 2>&1 || missing="$missing $tool"
  done
  [ -z "$missing" ] || say "WARNING: missing tools:$missing (install deps below)"
  say "Host deps (upstream list, run once on the build server):"
  say "  sudo apt-get install git-core gnupg flex bison gperf build-essential zip curl \\"
  say "    zlib1g-dev gcc-multilib g++-multilib libc6-dev-i386 lib32ncurses-dev \\"
  say "    x11proto-core-dev libx11-dev lib32z-dev ccache libgl1-mesa-dev libxml2-utils \\"
  say "    xsltproc unzip squashfs-tools python3-mako libssl-dev ninja-build lunzip \\"
  say "    syslinux syslinux-utils gettext genisoimage bc xorriso xmlstarlet meson \\"
  say "    glslang-tools git-lfs libelf-dev aapt zstd rdfind nasm rsync wget pkg-config"
  say "  plus: git-lfs, the 'repo' tool, and Rust via rustup (cargo-ndk,"
  say "  bindgen-cli 0.69.1, cbindgen, x86_64/i686-linux-android targets)."
}

preflight
[ "$PREFLIGHT_ONLY" = 1 ] && { say "Preflight only; stopping."; exit 0; }

# --- Sync (idempotent: repo init/sync are safe to re-run) ---
say "== Source sync =="
run mkdir -p "$WORKDIR"
if [ "$DRY_RUN" = 1 ]; then
  say "[dry-run] cd $WORKDIR"
  [ "$SKIP_SYNC" = 1 ] || {
    say "[dry-run] repo init -u $MANIFEST_URL -b $MANIFEST_BRANCH --git-lfs"
    say "[dry-run] repo sync -c --force-sync --no-tags --no-clone-bundle -j$JOBS --optimized-fetch --prune"
  }
else
  cd "$WORKDIR"
  command -v repo >/dev/null 2>&1 || die "'repo' tool not found; install it first (https://source.android.com/docs/setup/download)"
  if [ "$SKIP_SYNC" = 0 ]; then
    repo init -u "$MANIFEST_URL" -b "$MANIFEST_BRANCH" --git-lfs
    repo sync -c --force-sync --no-tags --no-clone-bundle -j"$JOBS" --optimized-fetch --prune
    # Record the exact resolved revisions for reproducibility.
    repo manifest -r -o "$WORKDIR/resolved-manifest.xml" || true
  fi
fi

# --- Build: vanilla variant, VM-only strips applied via build/strip-config.md ---
say "== Build (vanilla) =="
if [ "$DRY_RUN" = 1 ]; then
  say "[dry-run] cd $WORKDIR"
  say "[dry-run] export BLISS_BUILD_VARIANT=vanilla   # upstream default; no microG/FOSS bundle/GApps"
  say "[dry-run] # apply strips from build/strip-config.md (kernel/Mesa/firmware/app trims)"
  say "[dry-run] . build/envsetup.sh"
  say "[dry-run] lunch bliss_x86_64-userdebug"
  say "[dry-run] make blissify iso_img -j$JOBS"
  say "[dry-run] size report: out/target/product/x86_64/*.iso, system.img, vendor.img"
  say "Dry run complete; nothing was touched."
  exit 0
fi

cd "$WORKDIR"
export BLISS_BUILD_VARIANT=vanilla
# shellcheck disable=SC1091
. build/envsetup.sh
lunch bliss_x86_64-userdebug
make blissify iso_img -j"$JOBS"

say "== Size report =="
find out/target/product -maxdepth 2 \( -name '*.iso' -o -name 'system.img' \
  -o -name 'vendor.img' -o -name 'boot.img' -o -name 'ramdisk.img' \) \
  -exec du -h {} + 2>/dev/null || true
say "Next: build/package-image.sh turns this into a preinstalled qcow2.zst (<1GB target)."
